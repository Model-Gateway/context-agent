import SwiftUI
import AppKit

/// Tells when it has laid out its clip view and gutter.
private final class CodeScrollView: NSScrollView {
    var onTile: (() -> Void)?

    override func tile() {
        super.tile()
        onTile?()
    }
}

/// The editable text of one `EditorDocument`: a TextKit 1 `NSTextView`
/// (line numbers need the layout manager) beside its `EditorGutter` (line
/// numbers, and marks for what differs from the last commit, kept by
/// `ChangeTracker`), with tree-sitter colouring
/// (`TreeSitterHighlighter`) where a grammar exists, else line-based colouring
/// from `SyntaxHighlighter`, auto-indentation, the completion popup
/// (`CompletionController`: the language server's items when the project
/// has one, else the index's symbols, definitions spotted in the buffer,
/// keywords and words of the buffer), the server's diagnostics underlined,
/// and ⌘-click to the definition of an identifier.
struct CodeEditor: NSViewRepresentable {
    @Environment(AppState.self) private var appState
    var project: ProjectState
    var document: EditorDocument

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator
        coordinator.appState = appState
        coordinator.project = project

        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        // Or the font's leading comes on top of the fixed line height.
        layoutManager.usesFontLeading = false
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)

        let textView = CodeTextView(frame: .zero, textContainer: container)
        textView.isEditable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.identifier = TextFind.identifier
        textView.isIncrementalSearchingEnabled = true
        // The text view draws the current line's band with its background.
        textView.backgroundColor = Theme.nsSurface
        textView.font = Theme.Font.nsMono
        textView.textColor = Theme.nsTextPrimary
        textView.insertionPointColor = Theme.nsTextPrimary
        // With the gutter and the container's padding the text starts at 68 pt.
        textView.textContainerInset = NSSize(width: 3, height: 6)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.minSize = .zero
        textView.delegate = coordinator
        layoutManager.delegate = coordinator
        storage.delegate = coordinator

        let scrollView = CodeScrollView()
        scrollView.onTile = { [weak coordinator] in coordinator?.startAtLeftEdge() }
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let gutter = EditorGutter(scrollView: scrollView, textView: textView)
        scrollView.verticalRulerView = gutter
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        coordinator.attach(textView: textView, gutter: gutter, scrollView: scrollView)
        coordinator.replaceText(document.text)
        coordinator.appliedRevision = document.revision
        DispatchQueue.main.async {
            textView.window?.makeFirstResponder(textView)
            coordinator.revealPendingLine()
        }
        return scrollView
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.rememberPlace()
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.appState = appState
        coordinator.project = project
        if coordinator.appliedRevision != document.revision {
            coordinator.replaceText(document.text)
            coordinator.appliedRevision = document.revision
        }
        coordinator.textView?.isEditable = !document.truncated
        if coordinator.appliedDiagnostics != document.diagnostics {
            coordinator.applyDiagnostics(document.diagnostics)
        }
        if document.pendingLine != nil {
            DispatchQueue.main.async { coordinator.revealPendingLine() }
        }
        coordinator.tracker.follow(project)
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSLayoutManagerDelegate {
        let document: EditorDocument
        weak var appState: AppState?
        weak var project: ProjectState?
        weak var textView: CodeTextView?
        weak var gutter: EditorGutter?
        private weak var scrollView: NSScrollView?
        private var lastGutterOriginY: CGFloat = 0
        let completion = CompletionController()
        /// The lines that differ from the last commit.
        let tracker: ChangeTracker
        private var lastGitLook: Date = .now
        var appliedRevision = -1
        var appliedDiagnostics: [LspDiagnostic] = []

        /// Set while the text is replaced from the document, so the change
        /// is not fed back as an edit.
        private var replacing = false
        /// Characters edited since the last highlight pass.
        private var pendingEdit: NSRange?
        /// Whether the edit in flight is one typed identifier character.
        private var typedIdentifierCharacter = false
        /// The typed character when it is one of the server's completion triggers.
        private var typedTrigger: String?
        private var colors: [SyntaxHighlighter.TokenKind: NSColor] = [:]
        /// Set when the language has a grammar; the regex pass is then skipped.
        private var treeSitter: TreeSitterHighlighter?
        private var symbolLookup: Task<Void, Never>?
        private var lastSymbolWord: String?
        /// Identifiers and definitions in the buffer for completion, rebuilt
        /// at most once a second.
        private var bufferWords: Set<String> = []
        private var bufferDefinitions: [CompletionItem] = []
        private var bufferScanStamp: Date = .distantPast
        private var bufferScanDirty = true

        init(document: EditorDocument) {
            self.document = document
            tracker = ChangeTracker(document: document)
        }

        func attach(textView: CodeTextView, gutter: EditorGutter, scrollView: NSScrollView) {
            self.textView = textView
            self.gutter = gutter
            textView.onAppearanceChange = { [weak self] in
                self?.colors = [:]
                self?.highlightAll()
            }
            textView.onCommandClick = { [weak self] index in
                self?.jumpToDefinition(at: index)
            }
            // ⌘F on the Editor tab with the focus elsewhere (the tab strip, the inspector).
            NotificationCenter.default.addObserver(self, selector: #selector(showFindBar), name: TextFind.notification, object: nil)
            if let grammar = TreeSitterGrammars.name(forPath: document.path, language: document.language) {
                treeSitter = TreeSitterHighlighter(textView: textView, grammar: grammar) { [weak self] kind in
                    self?.color(for: kind) ?? Theme.nsTextPrimary
                }
            }
            tracker.onChange = { [weak self] in
                guard let self else { return }
                self.gutter?.changes = tracker.changes
            }
            gutter.describe = { [weak self] in self?.describe($0) ?? "" }
            gutter.onMarkClick = { [weak self] change, point in self?.openMenu(for: change, at: point) }
            textView.onFocus = { [weak self] in self?.lookAtGit() }
            NotificationCenter.default.addObserver(self, selector: #selector(lookAtGit), name: NSApplication.didBecomeActiveNotification, object: nil)
            completion.textView = textView
            completion.onAccept = { [weak self] item, range in
                self?.insert(item, replacing: range)
            }
            self.scrollView = scrollView
            lastGutterOriginY = scrollView.contentView.bounds.origin.y
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.clipBoundsChanged() }
            }
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.treeSitter?.visibleRangeChanged()
                    // After this layout pass: the gutter takes its room in it.
                    if self?.awaitsPosition == true { DispatchQueue.main.async { self?.revealPendingLine() } }
                }
            }
        }

        /// The gutter follows vertical scrolling only; a horizontal scroll
        /// leaves the line numbers where they are.
        private func clipBoundsChanged() {
            guard let scrollView else { return }
            treeSitter?.visibleRangeChanged()
            let originY = scrollView.contentView.bounds.origin.y
            guard originY != lastGutterOriginY else { return }
            lastGutterOriginY = originY
            gutter?.needsDisplay = true
        }

        // MARK: Text in and out

        func replaceText(_ text: String) {
            guard let textView, let storage = textView.textStorage else { return }
            replacing = true
            let selection = textView.selectedRange()
            storage.beginEditing()
            storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
            storage.setAttributes(baseAttributes, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
            textView.typingAttributes = baseAttributes
            textView.undoManager?.removeAllActions()
            replacing = false
            pendingEdit = nil
            bufferScanDirty = true
            highlightAll()
            gutter?.invalidateLines()
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selection.location, length), length: 0))
            applyDiagnostics(document.diagnostics)
            updateCursor()
            tracker.textChanged(wait: false)
        }

        private let baseAttributes: [NSAttributedString.Key: Any] = {
            let font = Theme.Font.nsMono
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = CodeTextView.lineHeight
            paragraph.maximumLineHeight = CodeTextView.lineHeight
            // A tab is as wide as four characters.
            paragraph.tabStops = []
            paragraph.defaultTabInterval = 4 * ("0" as NSString).size(withAttributes: [.font: font]).width
            return [.font: font, .foregroundColor: Theme.nsTextPrimary, .paragraphStyle: paragraph]
        }()

        // MARK: NSLayoutManagerDelegate

        /// A fixed line height leaves the extra room above the text; this
        /// puts the text in the middle, where the line numbers are.
        nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>, in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
            MainActor.assumeIsolated {
                let font = Theme.Font.nsMono
                baselineOffset.pointee = ((CodeTextView.lineHeight + font.ascender + font.descender) / 2).rounded()
            }
            return true
        }

        @objc private func showFindBar() {
            guard let textView else { return }
            TextFind.show(in: textView)
        }

        /// Whether this editor has been scrolled to where it starts.
        private var isPlaced = false
        /// A line to show, the place the document was left at, or, in a new
        /// editor, the start of the text.
        private var awaitsPosition: Bool { !isPlaced || document.pendingLine != nil || document.place != nil }

        func rememberPlace() {
            // Still waiting: what it waits for is truer than where it stands.
            guard !awaitsPosition, let textView, let scrollView, scrollView.contentView.bounds.height > 0 else { return }
            document.place = (textView.selectedRange(), scrollView.contentView.bounds.origin)
        }

        /// A new clip view stands at x = 0, which hides the first columns
        /// under the gutter.
        private func scrollToStart() {
            guard let scrollView else { return }
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: -clip.contentInsets.top))
            scrollView.reflectScrolledClipView(clip)
        }

        /// Until the editor is placed, a turn of the run loop after its first
        /// layout: so that the first frame drawn is not off to the side.
        func startAtLeftEdge() {
            guard !isPlaced, let clip = scrollView?.contentView, clip.bounds.height > 0,
                  abs(clip.bounds.origin.x + clip.contentInsets.left) > 0.5 else { return }
            scrollToStart()
        }

        /// Where the document was left, else the start of the text.
        private func returnToPlace() {
            guard let textView, let scrollView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
            guard let place = document.place else { return scrollToStart() }
            document.place = nil
            let length = (textView.string as NSString).length
            let start = min(place.selection.location, length)
            textView.setSelectedRange(NSRange(location: start, length: min(place.selection.length, length - start)))
            // The text view gets its full height, or the scroll stops short.
            layoutManager.ensureLayout(for: container)
            let clip = scrollView.contentView
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: place.scroll, size: clip.bounds.size)).origin)
            scrollView.reflectScrolledClipView(clip)
            updateCursor()
        }

        func revealPendingLine() {
            guard awaitsPosition, let textView, let gutter else { return }
            // A new editor may not be laid out yet. Centring a line in a
            // view without a height scrolls past it, so the line stays
            // pending until the clip view gets its size.
            guard let clip = textView.enclosingScrollView?.contentView, clip.bounds.height > 0 else { return }
            isPlaced = true
            guard let line = document.pendingLine else { return returnToPlace() }
            document.pendingLine = nil
            document.place = nil
            let selection = document.pendingSelection
            document.pendingSelection = nil
            let lineStart = gutter.characterIndex(ofLine: line)
            // A find-in-files match: select it, as far as the line still holds it.
            var selected = NSRange(location: lineStart, length: 0)
            if let selection {
                let string = textView.string as NSString
                let lineEnd = NSMaxRange(string.lineRange(for: NSRange(location: min(lineStart, string.length), length: 0)))
                let location = min(lineStart + max(0, selection.column - 1), lineEnd)
                selected = NSRange(location: location, length: max(0, min(selection.length, lineEnd - location)))
            }
            let start = selected.location
            textView.setSelectedRange(selected)
            guard let layoutManager = textView.layoutManager, let container = textView.textContainer, let scrollView = textView.enclosingScrollView else { return }
            layoutManager.ensureLayout(for: container)
            let glyph = layoutManager.glyphIndexForCharacter(at: min(start, max(0, layoutManager.numberOfGlyphs - 1)))
            let rect = layoutManager.numberOfGlyphs == 0 ? .zero : layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            // Up to the top of the content, which an open find bar pushes down.
            let y = max(-scrollView.contentView.contentInsets.top, rect.midY + textView.textContainerInset.height - scrollView.contentView.bounds.height / 2)
            // The gutter floats over the clip view, whose left edge is at
            // `-contentInsets.left`; x = 0 would hide the first columns under it.
            scrollView.contentView.scroll(to: NSPoint(x: -scrollView.contentView.contentInsets.left, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            if selected.length > 0 {
                // A match far along a long line, then the yellow flash over it.
                textView.scrollRangeToVisible(selected)
                textView.showFindIndicator(for: selected)
            }
            textView.window?.makeFirstResponder(textView)
            updateCursor()
        }

        // MARK: NSTextStorageDelegate

        nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                treeSitter?.willChangeContent(in: editedRange)
            }
        }

        nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                pendingEdit = pendingEdit.map { NSUnionRange($0, editedRange) } ?? editedRange
                treeSitter?.didChangeContent(in: editedRange, delta: delta)
            }
        }

        // MARK: NSTextViewDelegate

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            typedIdentifierCharacter = false
            typedTrigger = nil
            if let replacementString, replacementString.count == 1, let scalar = replacementString.unicodeScalars.first {
                typedIdentifierCharacter = isWord(scalar)
                if document.lspServer != nil, document.lspTriggers.contains(replacementString) {
                    typedTrigger = replacementString
                }
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard !replacing, let textView else { return }
            document.edited(textView.string)
            bufferScanDirty = true
            takeEdit()
            updateCursor()
            if let appState, let project {
                appState.scheduleLanguageServerSync(document, in: project)
                appState.scheduleAutoSave(document, in: project)
            }
            offerCompletion()
        }

        /// Colours, line numbers and marks after an edit.
        private func takeEdit() {
            let edit = pendingEdit
            pendingEdit = nil
            if let edit { highlight(edit) }
            let lines = gutter?.lineStarts.count ?? 0
            gutter?.invalidateLines()
            tracker.textChanged(line: (gutter?.position(ofCharacter: edit?.location ?? 0).line ?? 1) - 1, inserted: (gutter?.lineStarts.count ?? 0) - lines)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !replacing else { return }
            updateCursor()
            if completion.isVisible, let textView {
                let caret = textView.selectedRange()
                let word = completion.wordRange
                if caret.length > 0 || caret.location < word.location || caret.location > NSMaxRange(word) + 1 {
                    completion.dismiss()
                }
            }
            scheduleSymbolLookup()
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if completion.isVisible {
                switch commandSelector {
                case #selector(NSResponder.moveDown(_:)):
                    completion.move(by: 1)
                    return true
                case #selector(NSResponder.moveUp(_:)):
                    completion.move(by: -1)
                    return true
                case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
                    completion.accept()
                    return true
                case #selector(NSResponder.cancelOperation(_:)):
                    completion.dismiss()
                    return true
                default:
                    break
                }
            }
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                let indent = currentLineIndent()
                textView.insertText("\n" + indent, replacementRange: textView.selectedRange())
                return true
            case #selector(NSResponder.insertTab(_:)):
                textView.insertText(document.indentUnit, replacementRange: textView.selectedRange())
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                completion.dismiss()
                return false
            default:
                return false
            }
        }

        // MARK: Changes since the last commit

        /// A commit made in a terminal only shows when asked for: when the
        /// app or the text gets the focus back.
        @objc private func lookAtGit() {
            guard let appState, let project, project.isGitRepository, Date.now.timeIntervalSince(lastGitLook) > 2 else { return }
            lastGitLook = .now
            appState.scheduleGitRefresh(project)
        }

        /// The tooltip: what it is, and what was there before.
        private func describe(_ change: LineChange) -> String {
            guard change.kind != .added, let committed = tracker.committed?.lines, change.committed.upperBound <= committed.count else { return change.summary }
            let shown = change.committed.prefix(12).map { line in
                let text = committed.string(committed.starts[line]..<committed.contentEnd(line)).replacingOccurrences(of: "\t", with: "    ")
                return text.count > 120 ? text.prefix(120) + "…" : text
            }
            let more = change.committed.count > shown.count ? ["…"] : []
            return ([change.summary + (change.kind == .edited ? ", before:" : ":"), ""] + shown + more).joined(separator: "\n")
        }

        private func openMenu(for change: LineChange, at point: NSPoint) {
            guard let gutter, let window = gutter.window else { return }
            // Right after a keystroke the marks may lag behind the text.
            tracker.compareNow()
            guard let change = tracker.changes.first(where: { $0 == change }) ?? tracker.changes.first(where: { $0.lines.overlaps(change.lines) }) else { return }
            let several = tracker.changes.count > 1
            MenuPresenter.shared.open([
                MenuEntry("Go to next change", icon: "arrow-down") { [weak self] in self?.goToChange(after: change, step: 1) }.disabled(!several),
                MenuEntry("Go to previous change", icon: "arrow-up") { [weak self] in self?.goToChange(after: change, step: -1) }.disabled(!several),
                .divider,
                MenuEntry("Undo this change", icon: Icons.discard) { [weak self] in self?.undo(change) },
            ], at: gutter.convert(point, to: nil), in: window)
        }

        /// The next or previous one, around the ends of the file.
        private func goToChange(after change: LineChange, step: Int) {
            tracker.compareNow()
            let changes = tracker.changes
            guard let index = changes.firstIndex(of: change) else { return }
            document.pendingLine = changes[(index + step + changes.count) % changes.count].lines.lowerBound + 1
            revealPendingLine()
        }

        /// Puts the committed lines back; ⌘Z brings the change back.
        private func undo(_ change: LineChange) {
            tracker.compareNow()
            // The text may have been replaced while the menu was open.
            guard let textView, textView.isEditable, let storage = textView.textStorage, let committed = tracker.committed?.lines, tracker.changes.contains(change) else { return }
            let text = TextLines(textView.string)
            let target = text.span(change.lines)
            var replacement = committed.string(committed.span(change.committed))
            // The committed text has plain line ends, whatever the file has.
            if text.count > 1, text.starts[1] - text.contentEnd(0) == 2 { replacement = replacement.replacingOccurrences(of: "\n", with: "\r\n", options: .literal) }
            let range = NSRange(location: target.lowerBound, length: target.count)
            textView.breakUndoCoalescing()
            guard textView.shouldChangeText(in: range, replacementString: replacement) else { return }
            typedIdentifierCharacter = false
            typedTrigger = nil
            storage.replaceCharacters(in: range, with: NSAttributedString(string: replacement, attributes: baseAttributes))
            textView.didChangeText()
            textView.undoManager?.setActionName("Undo Change")
            textView.breakUndoCoalescing()
            textView.setSelectedRange(NSRange(location: min(range.location, storage.length), length: 0))
            tracker.compareNow()
            textView.window?.makeFirstResponder(textView)
        }

        // MARK: Highlighting

        private func color(for kind: SyntaxHighlighter.TokenKind) -> NSColor {
            if let cached = colors[kind] { return cached }
            let color = NSColor(SyntaxHighlighter.color(for: kind))
            colors[kind] = color
            return color
        }

        func highlightAll() {
            if let treeSitter {
                treeSitter.invalidateAll()
                return
            }
            guard let storage = textView?.textStorage else { return }
            highlight(NSRange(location: 0, length: storage.length))
        }

        /// Recolours the paragraphs covering `range`; the tokenizer works a
        /// line at a time, so nothing outside them can change.
        private func highlight(_ range: NSRange) {
            guard treeSitter == nil, let storage = textView?.textStorage else { return }
            let string = storage.string as NSString
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: string.length))
            let paragraphs = string.paragraphRange(for: clamped)
            let language = document.language
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: Theme.nsTextPrimary, range: paragraphs)
            string.enumerateSubstrings(in: paragraphs, options: [.byLines]) { [self] line, lineRange, _, _ in
                guard let line, !line.isEmpty else { return }
                for token in SyntaxHighlighter.tokenize(line, language: language) {
                    let local = NSRange(token.range, in: line)
                    storage.addAttribute(.foregroundColor, value: color(for: token.kind), range: NSRange(location: lineRange.location + local.location, length: local.length))
                }
            }
            storage.endEditing()
        }

        // MARK: Diagnostics

        /// Dotted underlines in the severity's colour; the message is the tooltip.
        func applyDiagnostics(_ diagnostics: [LspDiagnostic]) {
            appliedDiagnostics = diagnostics
            guard let textView, let layoutManager = textView.layoutManager, let gutter else { return }
            let length = (textView.string as NSString).length
            let all = NSRange(location: 0, length: length)
            layoutManager.removeTemporaryAttribute(.underlineStyle, forCharacterRange: all)
            layoutManager.removeTemporaryAttribute(.underlineColor, forCharacterRange: all)
            layoutManager.removeTemporaryAttribute(.toolTip, forCharacterRange: all)
            for diagnostic in diagnostics {
                guard let range = characterRange(of: diagnostic, in: gutter, length: length) else { continue }
                let color: NSColor = diagnostic.isError ? NSColor(Theme.danger) : (diagnostic.isWarning ? NSColor(Theme.warning) : NSColor(Theme.accent))
                layoutManager.addTemporaryAttributes([
                    .underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue,
                    .underlineColor: color,
                    .toolTip: diagnostic.source.map { "\($0): \(diagnostic.message)" } ?? diagnostic.message,
                ], forCharacterRange: range)
            }
        }

        private func characterRange(of diagnostic: LspDiagnostic, in gutter: EditorGutter, length: Int) -> NSRange? {
            let start = min(length, gutter.characterIndex(ofLine: diagnostic.line + 1) + diagnostic.character)
            var end = min(length, gutter.characterIndex(ofLine: diagnostic.endLine + 1) + diagnostic.endCharacter)
            if end <= start { end = min(length, start + 1) }
            guard end > start else { return nil }
            return NSRange(location: start, length: end - start)
        }

        // MARK: Cursor and symbols

        private func updateCursor() {
            guard let textView, let gutter else { return }
            if textView.updateCurrentRow() { gutter.needsDisplay = true }
            let caret = textView.selectedRange().location
            let (line, column) = gutter.position(ofCharacter: caret)
            if document.cursorLine != line { document.cursorLine = line }
            if document.cursorColumn != column { document.cursorColumn = column }
        }

        /// The identifier at the caret, looked up (debounced) for the status
        /// bar: the server's hover when there is one, else the index.
        private func scheduleSymbolLookup() {
            guard let textView else { return }
            let caret = textView.selectedRange().location
            let word = identifierRange(around: caret).map { (textView.string as NSString).substring(with: $0) }
            guard word != lastSymbolWord else { return }
            lastSymbolWord = word
            symbolLookup?.cancel()
            guard let word, word.count >= 2, let gutter else {
                document.cursorSymbol = nil
                document.cursorHover = nil
                return
            }
            let (line, column) = gutter.position(ofCharacter: caret)
            symbolLookup = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self, let appState, let project else { return }
                if document.lspServer != nil {
                    let hover = await appState.languageServerHover(for: document, line: line - 1, character: column - 1, in: project)
                    guard !Task.isCancelled, lastSymbolWord == word else { return }
                    document.cursorHover = hover.flatMap(Self.firstHoverLine)
                } else {
                    document.cursorHover = nil
                }
                let symbols = await appState.findSymbols(word, mode: .exact, limit: 5, in: project, preferring: document.path)
                guard !Task.isCancelled, lastSymbolWord == word else { return }
                document.cursorSymbol = symbols.first
            }
        }

        /// The signature line of a hover: the first non-empty line that is not a fence.
        static func firstHoverLine(_ contents: String) -> String? {
            contents.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("---") }
        }

        private func jumpToDefinition(at index: Int) {
            guard let textView, let appState, let project, let gutter, let range = identifierRange(around: index) else { return }
            let word = (textView.string as NSString).substring(with: range)
            let (line, column) = gutter.position(ofCharacter: index)
            appState.jumpToDefinition(of: word, line: line - 1, character: column - 1, from: document, in: project)
        }

        // MARK: Completion

        private func offerCompletion() {
            guard let textView else { return }
            let caret = textView.selectedRange()
            let hasServer = document.lspServer != nil
            let range = identifierRange(endingAt: caret.location) ?? NSRange(location: caret.location, length: 0)
            let prefix = (textView.string as NSString).substring(with: range)
            let minimum = hasServer ? 1 : 2
            let typed = typedIdentifierCharacter && prefix.count >= minimum
            let triggered = typedTrigger != nil
            let refining = completion.isVisible && prefix.count >= 1
            guard caret.length == 0, typed || triggered || refining else {
                completion.dismiss()
                return
            }
            typedTrigger = nil
            let local = localCandidates(prefix: prefix, hasServer: hasServer)
            guard let gutter else { return }
            let (line, column) = gutter.position(ofCharacter: caret.location)
            completion.present(prefix: prefix, wordRange: range, local: local) { [weak self] in
                guard let self, let appState, let project else { return [] }
                if hasServer {
                    let items = await appState.languageServerCompletions(for: document, line: line - 1, character: column - 1, in: project)
                    let lowered = prefix.lowercased()
                    return items
                        .filter { prefix.isEmpty || $0.label.lowercased().hasPrefix(lowered) || ($0.filterText?.lowercased().hasPrefix(lowered) ?? false) }
                        .map { CompletionItem(server: $0) }
                }
                guard prefix.count >= 2 else { return [] }
                let symbols = await appState.findSymbols(prefix, mode: .prefix, limit: 40, in: project, preferring: document.path)
                return symbols.map { CompletionItem(symbol: $0) }
            }
        }

        /// Definitions in the buffer (unsaved ones included), then keywords
        /// (unless the server supplies them) and words of the buffer.
        private func localCandidates(prefix: String, hasServer: Bool) -> [CompletionItem] {
            let lowered = prefix.lowercased()
            scanBuffer()
            var items: [CompletionItem] = []
            for definition in bufferDefinitions where (prefix.isEmpty || definition.label.lowercased().hasPrefix(lowered)) && definition.label != prefix {
                items.append(definition)
            }
            if !hasServer {
                for keyword in SyntaxHighlighter.keywords(for: document.language) where keyword.lowercased().hasPrefix(lowered) && keyword != prefix {
                    items.append(CompletionItem(keyword: keyword))
                }
            }
            guard !prefix.isEmpty else { return items }
            for word in bufferWords where word.lowercased().hasPrefix(lowered) && word != prefix {
                items.append(CompletionItem(word: word))
            }
            return items
        }

        /// Rebuilds `bufferWords` (identifiers of three or more characters)
        /// and `bufferDefinitions` (`fn name`, `class Name`, `let name`, …).
        private func scanBuffer() {
            guard bufferScanDirty, Date().timeIntervalSince(bufferScanStamp) > 1 else { return }
            let text = document.text
            let hyphens = hyphenatedWords
            var words: Set<String> = []
            var current: [UInt8] = []
            func flush() {
                if current.count >= 3, current.contains(where: { $0 != 0x2D }), let word = String(bytes: current, encoding: .utf8) { words.insert(word) }
                current.removeAll(keepingCapacity: true)
            }
            for byte in text.utf8 {
                let identifier = (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || (byte >= 0x30 && byte <= 0x39 && !current.isEmpty) || (hyphens && byte == 0x2D)
                if identifier { current.append(byte) } else { flush() }
            }
            flush()
            bufferWords = words
            bufferDefinitions = Self.definitions(in: text, path: document.path)
            bufferScanStamp = Date()
            bufferScanDirty = false
        }

        private static let definitionPattern: NSRegularExpression? = {
            let modifiers = #"(?:(?:pub(?:\([^)]*\))?|async|static|final|export|default|private|public|protected|abstract|const|unsafe|extern|override|open|fileprivate|internal|mutating|lazy|inline)\s+)*"#
            let keywords = #"(fn|func|function|def|class|struct|enum|trait|interface|protocol|extension|impl|type|typealias|let|var|const|val|mod|module|namespace|macro_rules!)"#
            return try? NSRegularExpression(pattern: "(?m)^[ \\t]*" + modifiers + keywords + #"\s+([A-Za-z_][A-Za-z0-9_]*)"#, options: [])
        }()

        /// Definitions by their introducing keyword, with the line they sit on
        /// as the signature.
        static func definitions(in text: String, path: String) -> [CompletionItem] {
            guard let regex = definitionPattern else { return [] }
            let string = text as NSString
            var items: [CompletionItem] = []
            var seen: Set<String> = []
            var lineStarts: [Int] = [0]
            for (offset, unit) in text.utf16.enumerated() where unit == 0x0A { lineStarts.append(offset + 1) }
            regex.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: string.length)) { match, _, _ in
                guard let match, match.numberOfRanges >= 3 else { return }
                let keyword = string.substring(with: match.range(at: 1))
                let name = string.substring(with: match.range(at: 2))
                guard seen.insert(name).inserted else { return }
                let kind: String
                switch keyword {
                case "fn", "func", "function", "def", "macro_rules!": kind = "function"
                case "class": kind = "class"
                case "struct", "extension", "impl": kind = "struct"
                case "enum": kind = "enum"
                case "trait", "interface", "protocol": kind = "interface"
                case "type", "typealias": kind = "type_alias"
                case "mod", "module", "namespace": kind = "module"
                default: kind = "variable"
                }
                let lineRange = string.lineRange(for: match.range)
                let signature = string.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                var low = 0, high = lineStarts.count - 1
                while low < high {
                    let mid = (low + high + 1) / 2
                    if lineStarts[mid] <= match.range.location { low = mid } else { high = mid - 1 }
                }
                items.append(CompletionItem(bufferDefinition: name, kind: kind, signature: String(signature.prefix(80)), path: path, line: low + 1))
            }
            return items
        }

        private func insert(_ item: CompletionItem, replacing range: NSRange) {
            guard let textView else { return }
            var target = range
            if let edit = item.replaceRange, let gutter, edit.startLine == edit.endLine {
                let length = (textView.string as NSString).length
                let start = min(length, gutter.characterIndex(ofLine: edit.startLine + 1) + edit.startCharacter)
                let end = min(length, gutter.characterIndex(ofLine: edit.endLine + 1) + edit.endCharacter)
                if end >= start, start <= range.location, end >= range.location {
                    target = NSRange(location: start, length: max(end, NSMaxRange(range)) - start)
                }
            }
            replacing = true
            textView.insertText(item.insertText, replacementRange: target)
            replacing = false
            document.edited(textView.string)
            takeEdit()
            bufferScanDirty = true
            updateCursor()
            if let appState, let project {
                appState.scheduleLanguageServerSync(document, in: project)
                appState.scheduleAutoSave(document, in: project)
            }
        }

        // MARK: Text helpers

        private func currentLineIndent() -> String {
            guard let textView else { return "" }
            let string = textView.string as NSString
            let line = string.lineRange(for: NSRange(location: textView.selectedRange().location, length: 0))
            let text = string.substring(with: line)
            return String(text.prefix { $0 == " " || $0 == "\t" })
        }

        /// The identifier whose last character sits right before `location`.
        private func identifierRange(endingAt location: Int) -> NSRange? {
            guard let textView else { return nil }
            let string = textView.string as NSString
            var start = location
            while start > 0, isWord(string.character(at: start - 1)) { start -= 1 }
            return start < location ? NSRange(location: start, length: location - start) : nil
        }

        /// The identifier containing or touching `location`.
        private func identifierRange(around location: Int) -> NSRange? {
            guard let textView else { return nil }
            let string = textView.string as NSString
            var start = location, end = location
            while start > 0, isWord(string.character(at: start - 1)) { start -= 1 }
            while end < string.length, isWord(string.character(at: end)) { end += 1 }
            guard end > start else { return nil }
            let range = NSRange(location: start, length: end - start)
            // Not an identifier when it starts with a digit.
            let first = string.character(at: start)
            return Self.isIdentifierStart(first) || (hyphenatedWords && first == 0x2D) ? range : nil
        }

        /// CSS and HTML names (`btn-primary`, `--brand`, `aria-label`) keep their hyphens.
        private var hyphenatedWords: Bool { document.language == .css || document.language == .html }

        private func isWord(_ unit: unichar) -> Bool {
            Self.isIdentifier(unit) || (hyphenatedWords && unit == 0x2D)
        }

        private func isWord(_ scalar: Unicode.Scalar) -> Bool {
            scalar.value < 0x10000 && isWord(unichar(scalar.value))
        }

        private static func isIdentifier(_ unit: unichar) -> Bool {
            isIdentifierStart(unit) || (unit >= 0x30 && unit <= 0x39)
        }

        private static func isIdentifierStart(_ unit: unichar) -> Bool {
            (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) || unit == 0x5F
        }
    }
}

// MARK: - Text view

/// Adds the band behind the current line, ⌘-click (go to definition) and the
/// appearance hook to `NSTextView`.
final class CodeTextView: NSTextView {
    static let lineHeight: CGFloat = 20

    var onCommandClick: ((Int) -> Void)?
    var onAppearanceChange: (() -> Void)?
    var onFocus: (() -> Void)?

    /// The row the caret is on, across the whole view; none while text is selected.
    private(set) var currentRow: NSRect?

    /// Follows the caret; true when the row changed.
    func updateCurrentRow() -> Bool {
        let selection = selectedRange()
        let row = selection.length == 0 ? rowRect(atCharacter: selection.location) : nil
        guard row != currentRow else { return false }
        for old in [currentRow, row] {
            if let old { setNeedsDisplay(NSRect(x: 0, y: old.minY, width: bounds.width, height: old.height)) }
        }
        currentRow = row
        return true
    }

    /// The row of a character, or the empty one after the last line break.
    func rowRect(atCharacter index: Int) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        layoutManager.ensureLayout(for: textContainer)
        let length = (string as NSString).length
        var rect = layoutManager.extraLineFragmentRect
        if index < length || (rect.isEmpty && length > 0) {
            rect = layoutManager.lineFragmentRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: min(index, length - 1)), effectiveRange: nil)
        }
        return NSRect(x: 0, y: rect.minY + textContainerInset.height, width: bounds.width, height: Self.lineHeight)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let currentRow else { return }
        Theme.nsSurfaceRaised.setFill()
        NSRect(x: 0, y: currentRow.minY, width: bounds.width, height: currentRow.height).intersection(rect).fill()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), let onCommandClick {
            let point = convert(event.locationInWindow, from: nil)
            let index = characterIndexForInsertion(at: point)
            if index < (string as NSString).length {
                onCommandClick(index)
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }
}
