import AppKit
import Neon
import RangeState
import SwiftTreeSitter
import SwiftTreeSitterLayer
import TreeSitterClient

/// Incremental tree-sitter colouring for `CodeEditor`: Neon's
/// `TreeSitterClient` reparses after each edit (in the background for big
/// changes, injected languages included) and its `TextSystemStyler` recolours
/// what is visible. Unlike Neon's `TextViewHighlighter` it leaves the text
/// storage's delegate to the editor, which forwards edits here, and it only
/// touches the layout manager's temporary foreground colour, so the
/// diagnostics' temporary underlines stay put.
@MainActor
final class TreeSitterHighlighter {
    private let textView: NSTextView
    private let client: TreeSitterClient
    private let styler: TextSystemStyler<ForegroundColorInterface>
    private let buffer = RangeInvalidationBuffer()

    /// nil when the grammar has no configuration or the client cannot start.
    init?(textView: NSTextView, grammar: String, color: @escaping (SyntaxHighlighter.TokenKind) -> NSColor) {
        guard let storage = textView.textStorage, let layoutManager = textView.layoutManager,
              let configuration = TreeSitterGrammars.configuration(named: grammar) else { return nil }
        self.textView = textView
        let buffer = buffer
        do {
            client = try TreeSitterClient(
                rootLanguageConfig: configuration,
                configuration: .init(
                    languageProvider: { TreeSitterGrammars.configuration(named: $0) },
                    contentProvider: { [storage] in LanguageLayer.Content(string: storage.string, limit: $0) },
                    contentSnapshopProvider: { [storage] in LanguageLayer.ContentSnapshot(string: storage.string, limit: $0) },
                    lengthProvider: { [storage] in storage.length },
                    invalidationHandler: { buffer.invalidate(.set($0)) },
                    locationTransformer: { _ in nil }
                )
            )
        } catch {
            NSLog("tree-sitter: %@ client failed: %@", grammar, String(describing: error))
            return nil
        }
        // Reads the storage at query time, so predicates see the current text.
        let resolved = client.tokenProvider(with: { [storage] in storage.string.predicateTextProvider($0, $1) })
        // Neon's synchronous answers skip the queries' predicates: after an
        // edit every Python name would match "a constructor starts with a
        // capital". The asynchronous ones honour them.
        let tokens = TokenProvider(syncValue: { _ in nil }, mainActorAsyncValue: { await resolved.async(isolation: MainActor.shared, $0) })
        let isCode = !["bash", "css", "html", "json", "markdown", "toml", "yaml"].contains(grammar)
        let interface = ForegroundColorInterface(layoutManager: layoutManager, storage: storage) { token in
            (isCode ? Self.codeKind(of: token, in: storage) : Self.kind(of: token, in: storage)).map(color)
        }
        let styler = TextSystemStyler(textSystem: interface, tokenProvider: tokens)
        self.styler = styler
        buffer.invalidationHandler = { [weak textView] target in
            styler.invalidate(target)
            styler.validate(.range(textView?.visibleTextRange ?? NSRange(location: 0, length: storage.length)))
        }
    }

    // MARK: Edits (forwarded from the text storage's delegate)

    /// `willProcessEditing`: hold invalidations until the edit is laid out.
    func willChangeContent(in range: NSRange) {
        buffer.beginBuffering()
        client.willChangeContent(in: range)
    }

    /// `didProcessEditing`, with the edited range as the storage reports it
    /// (the new text) and the change in length.
    func didChangeContent(in range: NSRange, delta: Int) {
        let previous = NSRange(location: range.location, length: range.length - delta)
        client.didChangeContent(in: previous, delta: delta)
        styler.didChangeContent(in: previous, delta: delta)
        // Styling inside `processEditing` is unsafe; the next turn of the run
        // loop is the first point TextKit 1 offers after it.
        DispatchQueue.main.async { [buffer] in buffer.endBuffering() }
    }

    // MARK: Styling

    /// Recolours everything, e.g. after an appearance change.
    func invalidateAll() {
        buffer.invalidate(.all)
    }

    /// Colours what scrolled or resized into view.
    func visibleRangeChanged() {
        styler.validate(.range(textView.visibleTextRange))
    }

    /// A capture name ("keyword.function", "string.special.key") as one of
    /// the theme's token kinds; nil leaves the text in the default colour.
    /// Later captures win, so an unmapped one never undoes an earlier colour.
    static func kind(of token: Token, in storage: NSTextStorage) -> SyntaxHighlighter.TokenKind? {
        let name = token.name
        let head = name.prefix { $0 != "." }
        switch head {
        case "comment": return .comment
        case "string": return name == "string.special.key" ? .key : .string
        case "character", "escape": return .string
        case "keyword", "boolean", "tag", "include", "conditional", "repeat", "exception": return .keyword
        case "number", "float": return .number
        case "type", "constructor", "namespace", "module": return .type
        case "function", "method": return .function
        case "property", "attribute", "label": return .key
        case "variable": return name == "variable.builtin" ? .keyword : nil
        // Rust captures numeric literals as `constant.builtin` too.
        case "constant":
            if name == "constant.numeric" { return .number }
            guard name == "constant.builtin" else { return nil }
            return startsWithDigit(token.range, in: storage) ? .number : .keyword
        // Markdown.
        case "text":
            switch name {
            case "text.title": return .keyword
            case "text.literal", "text.uri", "text.reference": return .string
            default: return nil
            }
        default: return nil
        }
    }

    /// In a programming language: colour is for keywords, literals, types and
    /// the names of functions where they are defined. Calls and properties,
    /// most of any code, stay in the text's colour.
    private static func codeKind(of token: Token, in storage: NSTextStorage) -> SyntaxHighlighter.TokenKind? {
        let name = token.name
        let string = storage.string as NSString
        guard token.range.length > 0, NSMaxRange(token.range) <= string.length else { return nil }
        switch name.prefix(while: { $0 != "." }) {
        case "property", "label": return nil
        case "function", "method":
            return name == "function.macro" || isDefinition(token.range, in: string) ? .function : nil
        // `and`, `is`, `not in`.
        case "operator": return isLetter(string.character(at: token.range.location)) ? .keyword : nil
        // `class _Handler`: grammars tell types by their capital.
        case "variable" where word(before: token.range.location, in: string) == "class": return .type
        default: return kind(of: token, in: storage)
        }
    }

    private static let definers: Set<String> = ["def", "fn", "func", "function", "fun"]

    /// Whether the function named at `range` is defined there: after `def`
    /// and the like, before `= …` or `: …` (a function in a variable), or
    /// with a body right after its parameters (a JavaScript method).
    private static func isDefinition(_ range: NSRange, in string: NSString) -> Bool {
        if let word = word(before: range.location, in: string), definers.contains(word) { return true }
        var index = NSMaxRange(range)
        let end = min(string.length, index + 400)
        func skipSpaces() { while index < end, string.character(at: index) == 0x20 { index += 1 } }
        skipSpaces()
        guard index < end else { return false }
        let next = string.character(at: index)
        if next == UInt16(UInt8(ascii: "=")) || next == UInt16(UInt8(ascii: ":")) {
            return index + 1 < end && ![next, UInt16(UInt8(ascii: ":"))].contains(string.character(at: index + 1))
        }
        // Go: `func (s *Server) name(…)`.
        if range.location >= 2, string.character(at: range.location - 1) == 0x20, string.character(at: range.location - 2) == UInt16(UInt8(ascii: ")")) {
            let line = string.lineRange(for: NSRange(location: range.location, length: 0))
            if string.substring(with: line).hasPrefix("func ") { return true }
        }
        guard next == UInt16(UInt8(ascii: "(")), range.location == 0 || string.character(at: range.location - 1) != UInt16(UInt8(ascii: ".")) else { return false }
        var depth = 0
        while index < end {
            let unit = string.character(at: index)
            index += 1
            if unit == UInt16(UInt8(ascii: "(")) { depth += 1 }
            if unit == UInt16(UInt8(ascii: ")")) { depth -= 1 }
            if depth == 0 { break }
        }
        skipSpaces()
        return index < end && string.character(at: index) == UInt16(UInt8(ascii: "{"))
    }

    /// The word that ends, spaces aside, right before `location` on its line.
    private static func word(before location: Int, in string: NSString) -> String? {
        var end = location
        while end > 0, string.character(at: end - 1) == 0x20 { end -= 1 }
        var start = end
        while start > 0, end - start < 12, isLetter(string.character(at: start - 1)) { start -= 1 }
        return end < location && start < end ? string.substring(with: NSRange(location: start, length: end - start)) : nil
    }

    private static func isLetter(_ unit: unichar) -> Bool {
        (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A)
    }

    private static func startsWithDigit(_ range: NSRange, in storage: NSTextStorage) -> Bool {
        let string = storage.string as NSString
        var index = range.location
        guard index < string.length else { return false }
        if string.character(at: index) == 0x2D, index + 1 < string.length { index += 1 }
        let unit = string.character(at: index)
        return unit >= 0x30 && unit <= 0x39
    }
}

/// Applies token colours as layout-manager temporary attributes, touching
/// nothing but `.foregroundColor`.
@MainActor
private struct ForegroundColorInterface: TextSystemInterface {
    let layoutManager: NSLayoutManager
    let storage: NSTextStorage
    let color: (Token) -> NSColor?

    var content: NSTextStorage { storage }

    func applyStyles(for application: TokenApplication) {
        let length = storage.length
        if let range = application.range, application.action == .replace {
            layoutManager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSIntersectionRange(range, NSRange(location: 0, length: length)))
        }
        for token in application.tokens {
            guard let color = color(token) else { continue }
            layoutManager.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: NSIntersectionRange(token.range, NSRange(location: 0, length: length)))
        }
    }
}
