import SwiftUI

/// The model's reasoning behind an activity line: text alone when the line
/// holds nothing else, else a row "Thought for 4s ›" among the other steps
/// that opens it. A click anywhere in that text closes it again.
struct ThinkingView: View {
    var turn: AssistantTurn
    /// The reasoning is all there is to show.
    var isAlone: Bool

    @State private var isExpanded = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(turn: AssistantTurn, isAlone: Bool = false) {
        self.turn = turn
        self.isAlone = isAlone
    }

    var body: some View {
        if isAlone {
            text.padding(.vertical, 2)
        } else {
            DisclosureRow(isExpanded: $isExpanded) {
                Group {
                    if turn.isThinking {
                        ActivitySpinner()
                    } else {
                        Image(icon: Icons.thinking)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .frame(width: 18, height: 18)
                .padding(.trailing, 2)
                .accessibilityHidden(true)
                Text(label)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textSecondary)
            } content: {
                text
                    .padding(.leading, 32)
                    .padding(.bottom, 4)
                    // Simultaneous, so drag-to-select still reaches the text.
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { collapse() })
                    .help("Click to collapse")
                    .accessibilityAction(named: "Collapse") { collapse() }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
        }
    }

    /// One `Text` holding the whole reasoning is re-laid out on every 33 ms
    /// flush, which stalls the main thread once it runs to tens of KB. While
    /// streaming only the tail is shown; once finished each paragraph is its
    /// own `Text`, so layout cost stays per paragraph rather than per document.
    private var text: some View {
        VStack(alignment: .leading, spacing: 8) {
            if turn.isThinking {
                reasoningText(Self.streamingTail(turn.reasoning))
            } else {
                ForEach(Array(Self.paragraphs(turn.reasoning).enumerated()), id: \.offset) { _, paragraph in
                    reasoningText(paragraph)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var label: String {
        if turn.isThinking { return "Thinking" }
        return ActivitySummary.thinking(turn.thinkingDuration)
    }

    private func collapse() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isExpanded = false }
    }

    private func reasoningText(_ text: String) -> some View {
        Text(text)
            .font(Theme.Font.secondary)
            .foregroundStyle(Theme.textSecondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .selectableText()
    }

    /// Characters of live reasoning shown while it streams.
    static let streamingTailLength = 1_500

    /// The last `streamingTailLength` characters, starting at a line (else
    /// word) boundary and led by "…" when anything was cut.
    static func streamingTail(_ reasoning: String) -> String {
        guard reasoning.utf8.count > streamingTailLength else { return reasoning }
        var tail = reasoning.suffix(streamingTailLength)
        if let newline = tail.firstIndex(of: "\n") {
            tail = tail[tail.index(after: newline)...]
        } else if let space = tail.firstIndex(of: " ") {
            tail = tail[tail.index(after: space)...]
        }
        return "…" + tail
    }

    /// Blank-line separated paragraphs, trimmed, empties dropped.
    static func paragraphs(_ reasoning: String) -> [String] {
        reasoning
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

#Preview("Thinking") {
    let thinking = AssistantTurn(
        text: "",
        reasoning: "The failing test asserts on the sorted order of the cards. The comparator uses `created_at`, but the fixture only sets `updated_at`…",
        isStreaming: true,
        isThinking: true,
        step: 2,
        thinkingStarted: Date().addingTimeInterval(-1.2)
    )
    let finished = AssistantTurn(
        text: "Here is the fix.",
        reasoning: "The failing test asserts on the sorted order of the cards.",
        isStreaming: false,
        isThinking: false,
        step: 3,
        thinkingStarted: Date().addingTimeInterval(-4),
        thinkingDuration: 2.7
    )
    return VStack(alignment: .leading, spacing: 16) {
        ThinkingView(turn: thinking)
        ThinkingView(turn: finished)
    }
    .frame(width: 560)
    .padding(24)
    .background(Theme.canvas)
}
