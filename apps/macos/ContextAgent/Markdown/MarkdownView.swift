import SwiftUI

/// Renders markdown (assistant messages, outcome summaries) with the Theme
/// fonts. Blocks come from `MarkdownParser`; inline syntax goes through
/// `AttributedString(markdown:)` so emphasis, code spans and links work.
/// Links are tinted `accent` and open through the `openURL` environment.
struct MarkdownView: View {
    private let blocks: [MarkdownBlock]

    /// Parsed blocks by source text; rows rebuild whenever they scroll back into view.
    private static let parsed = RenderCache<String, [MarkdownBlock]>(countLimit: 512)

    init(_ markdown: String) {
        blocks = Self.parsed.value(for: markdown) { MarkdownParser.parse(markdown) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownBlockView(block: blocks[index], isFirst: index == 0)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Inline markdown → `AttributedString` with the app's code and link styling.
enum MarkdownInline {
    /// `**strong**` runs are drawn in `font` at `strong`, medium rather than
    /// the default bold: models mark a phrase in most sentences, and heavier
    /// runs make the whole answer shout. A heading passes its own weight.
    static func render(_ text: String, font: Font = Theme.Font.body, strong: Font.Weight = .medium) -> AttributedString {
        renderCache.value(for: RenderKey(text: text, font: font, strong: strong)) { uncachedRender(text, font: font, strong: strong) }
    }

    private struct RenderKey: Hashable {
        var text: String
        var font: Font
        var strong: Font.Weight
    }

    private static let renderCache = RenderCache<RenderKey, AttributedString>(countLimit: 2048)

    private static func uncachedRender(_ text: String, font: Font, strong weight: Font.Weight) -> AttributedString {
        var result: AttributedString
        if let parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            result = parsed
        } else {
            result = AttributedString(text)
        }
        let runs = result.runs.map { ($0.range, $0.inlinePresentationIntent, $0.link) }
        for (range, intent, link) in runs {
            if let intent, intent.contains(.code) {
                result[range].font = Theme.Font.mono
                result[range].backgroundColor = Theme.codeBackground
            } else if let intent, intent.contains(.stronglyEmphasized) {
                let strong = font.weight(weight)
                result[range].font = intent.contains(.emphasized) ? strong.italic() : strong
                result[range].inlinePresentationIntent = intent.subtracting([.stronglyEmphasized, .emphasized])
            }
            if link != nil {
                result[range].foregroundColor = Theme.accent
                result[range].underlineStyle = .single
            }
        }
        return result
    }
}

// MARK: - Blocks

private struct MarkdownBlockView: View {
    let block: MarkdownBlock
    /// The first block of its text: a heading there needs no room above.
    var isFirst = false

    var body: some View {
        switch block {
        case .heading(let level, let text):
            let style = headingStyle(level)
            InlineText(text, font: .app(size: style.size, weight: style.weight), strong: style.weight)
                .padding(.top, isFirst ? 0 : style.above)
                .padding(.bottom, -3)
        case .paragraph(let text):
            InlineText(text, font: Theme.Font.body)
        case .bulletList(let items):
            MarkdownListView(items: items, ordered: false, start: 1)
        case .orderedList(let items, let start):
            MarkdownListView(items: items, ordered: true, start: start)
        case .blockquote(let blocks):
            MarkdownQuoteView(blocks: blocks)
        case .codeFence(let language, let code):
            CodeBlockView(code: code, language: language)
        case .table(let headers, let rows):
            MarkdownTableView(headers: headers, rows: rows)
        case .horizontalRule:
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .padding(.vertical, 4)
                .accessibilityHidden(true)
        }
    }

    /// Close to the text in size: the room above a heading sets it apart,
    /// and it sits nearer to what it introduces.
    private func headingStyle(_ level: Int) -> (size: CGFloat, weight: Font.Weight, above: CGFloat) {
        switch level {
        case 1: return (17, .semibold, 14)
        case 2: return (15.5, .semibold, 12)
        case 3: return (14.5, .semibold, 9)
        default: return (14, .medium, 6)
        }
    }
}

/// File names that resolve to project files render as chips
/// (FileReferences.swift) when a `FileReferenceContext` is in the environment.
private struct InlineText: View {
    let text: String
    let font: Font
    let strong: Font.Weight

    @Environment(\.fileReferences) private var files
    @State private var hoveredReference: Int?

    init(_ text: String, font: Font, strong: Font.Weight = .medium) {
        self.text = text
        self.font = font
        self.strong = strong
    }

    var body: some View {
        let rendered = MarkdownInline.rendered(text, font: font, strong: strong, files: files)
        rendered.text
            .font(font)
            .lineSpacing(ChatMetrics.lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .selectableText()
            .fileReferenceChips(paths: rendered.paths, files: files, hovered: $hoveredReference)
            .padding(.vertical, ChatMetrics.lineInset)
    }
}

private struct MarkdownListView: View {
    let items: [MarkdownListItem]
    let ordered: Bool
    let start: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(items.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(ordered ? "\(start + index)." : "•")
                        .font(Theme.Font.body)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(minWidth: 16, alignment: .trailing)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        if !items[index].text.isEmpty {
                            InlineText(items[index].text, font: Theme.Font.body)
                        }
                        ForEach(items[index].nested.indices, id: \.self) { nestedIndex in
                            MarkdownBlockView(block: items[index].nested[nestedIndex])
                        }
                    }
                }
            }
        }
        .padding(.leading, 4)
    }
}

private struct MarkdownQuoteView: View {
    let blocks: [MarkdownBlock]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.borderStrong)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(blocks.indices, id: \.self) { index in
                    MarkdownBlockView(block: blocks[index])
                }
            }
            .foregroundStyle(Theme.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct MarkdownTableView: View {
    let headers: [String]
    let rows: [[String]]

    @Environment(\.isCompactChat) private var isCompact

    var body: some View {
        // Many columns share a narrow chat badly: they get room to scroll.
        if isCompact, headers.count > 3 {
            ScrollView(.horizontal, showsIndicators: false) {
                grid.frame(width: CGFloat(headers.count) * 130)
            }
        } else {
            grid
        }
    }

    private var grid: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(headers.indices, id: \.self) { column in
                    cell(headers[column], font: .app(size: 13, weight: .medium))
                        .background(Theme.surfaceRaised)
                }
            }
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row].indices, id: \.self) { column in
                        cell(rows[row][column], font: Theme.Font.secondary)
                    }
                }
            }
        }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
    }

    private func cell(_ text: String, font: Font) -> some View {
        InlineText(text, font: font)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.border).frame(height: 1)
            }
    }
}

#Preview("Markdown") {
    let sample = """
    # Summary

    The parser handles **bold**, *italic*, `inline code` and [links](https://example.com).
    A second line in the same paragraph.

    ## Changes
    - Edited `src/app.rs`
      - nested item with `code`
      - another
    - Ran the tests

    1. First
    2. Second
       - sub bullet

    > A quoted note with **emphasis**.

    ```rust
    fn main() {
        println!("hello"); // greet
    }
    ```

    | File | Status |
    |---|---|
    | `src/app.rs` | modified |
    | `README.md` | added |

    ---

    ```json
    {"unterminated": true
    """
    return ScrollView {
        MarkdownView(sample)
            .padding(24)
            .frame(width: 640)
    }
    .frame(height: 720)
    .background(Theme.canvas)
}
