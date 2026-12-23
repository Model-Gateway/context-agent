import SwiftUI

// What the Inspector's sections are made of: flat blocks between hairlines,
// a heading with a value or a "…" menu at its end, and "label … value" rows.

/// One section: 16 pt at the sides, 14 above and below, a hairline under it.
struct InspectorSection<Content: View>: View {
    var spacing: CGFloat = 8
    var isLast = false
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hairline(isLast ? [] : .bottom)
    }
}

/// "Context ······ 24K of 1M  …"
struct InspectorHeading<Trailing: View>: View {
    var title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing
        }
        .font(Theme.Font.caption)
        .foregroundStyle(Theme.textSecondary)
        .lineLimit(1)
        .frame(height: 18)
    }
}

/// "label ····· value". The value is one line unless `lines` allows more.
struct InspectorRow<Value: View>: View {
    var label: String
    var lines = 1
    @ViewBuilder var value: Value

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
            value
                .font(.app(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .monospacedDigit()
                .lineLimit(lines)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 16)
        .accessibilityElement(children: .combine)
    }
}

extension InspectorRow where Value == Text {
    init(_ label: String, _ value: String, tint: Color = Theme.textPrimary, lines: Int = 1) {
        self.init(label: label, lines: lines) { Text(verbatim: value).foregroundStyle(tint) }
    }
}

/// The "…" at the end of a heading.
struct InspectorMenu: View {
    var label: String
    @MenuBuilder let entries: @MainActor () -> [MenuEntry]

    @State private var hovering = false

    var body: some View {
        MenuButton(alignment: .trailing, entries: entries) {
            Image(icon: Icons.more)
                .font(.system(size: 11.5))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textTertiary)
                .frame(width: 24, height: 20)
                .background(hovering ? Theme.surfaceRaised : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
        // The dots, not the hover square, line up with the values below.
        .padding(.trailing, -5)
    }
}

/// A quiet or a warning line of a section.
struct InspectorNote: View {
    var text: String
    var tint: Color = Theme.textTertiary

    init(_ text: String, tint: Color = Theme.textTertiary) {
        self.text = text
        self.tint = tint
    }

    var body: some View {
        Text(verbatim: text)
            .font(Theme.Font.caption)
            .foregroundStyle(tint)
            .lineLimit(4)
            .fixedSize(horizontal: false, vertical: true)
            .selectableText()
    }
}

enum InspectorFormat {
    /// 340 → "340", 4_100 → "4.1K", 24_000 → "24K", 1_047_576 → "1M".
    static func tokens(_ count: Int) -> String {
        TranscriptFormat.tokens(count).uppercased().replacingOccurrences(of: ".0M", with: "M")
    }

    /// "1 file", "4 files".
    static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
