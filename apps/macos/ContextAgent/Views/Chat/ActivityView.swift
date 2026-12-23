import SwiftUI

/// Which activity lines and tool rows the user opened. A line moves from the
/// live turn to the committed rows, and leaves the view tree when it scrolls
/// far away: what was open stays open. Not observed, so opening one line
/// redraws only that line.
@MainActor
final class ActivityMemory {
    var lines: Set<String> = []
    var calls: Set<String> = []
    /// Lines changed per file, by outcome (`RunContext`).
    var changes: [String: [String: RunContext.LineChanges]] = [:]
}

/// What the agent is doing right now, at the end of the transcript.
struct ActivityAction: Equatable {
    var text: String
    /// Long steps count their seconds from here.
    var since: Date?
    /// False while it is the user's turn (an approval).
    var isWorking = true
}

/// One stretch of work as a quiet line: "Thought for 4s, read 5 files ›"
/// once it is over, a small spinner and the current step while it runs. Both
/// forms are 22 pt tall, so nothing moves when one becomes the other. A
/// click opens what is behind it: the reasoning, each tool call with its
/// arguments and output, answered approvals and run notes.
struct ActivityView: View, Equatable {
    var id: String
    /// Committed steps.
    var steps: [ActivityStep]
    /// What the run is still adding, drawn after `steps`. Apart from them so
    /// that a streamed event never touches (or compares) the committed ones.
    var liveTools: ToolGroup?
    var liveThinking: AssistantTurn?
    var action: ActivityAction?
    /// The find cursor is on one of the steps: they open.
    var isCurrentMatch = false
    var memory: ActivityMemory?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded: Bool
    @State private var hovering = false

    init(id: String, steps: [ActivityStep], liveTools: ToolGroup? = nil, liveThinking: AssistantTurn? = nil, action: ActivityAction? = nil, isCurrentMatch: Bool = false, memory: ActivityMemory? = nil) {
        self.id = id
        self.steps = steps
        self.liveTools = liveTools
        self.liveThinking = liveThinking
        self.action = action
        self.isCurrentMatch = isCurrentMatch
        self.memory = memory
        _isExpanded = State(initialValue: isCurrentMatch || memory?.lines.contains(id) == true)
    }

    nonisolated static func == (lhs: ActivityView, rhs: ActivityView) -> Bool {
        lhs.id == rhs.id && lhs.action == rhs.action && lhs.isCurrentMatch == rhs.isCurrentMatch
            && lhs.steps == rhs.steps && lhs.liveTools == rhs.liveTools && lhs.liveThinking == rhs.liveThinking
    }

    static let height: CGFloat = 22

    private var hasDetails: Bool { !steps.isEmpty || liveTools != nil || liveThinking != nil }

    private var allSteps: [ActivityStep] {
        steps + (liveTools.map { [.tools($0)] } ?? []) + (liveThinking.map { [.thinking($0)] } ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasDetails {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isExpanded.toggle() }
                } label: {
                    line
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                .accessibilityHint("Shows or hides the steps")
            } else {
                line
            }
            if isExpanded, hasDetails {
                details
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: isExpanded) { _, open in
            if open { memory?.lines.insert(id) } else { memory?.lines.remove(id) }
        }
        .onChange(of: isCurrentMatch) { _, match in
            if match { isExpanded = true }
        }
    }

    // MARK: - The line

    private var line: some View {
        HStack(spacing: 6) {
            if let action {
                if action.isWorking {
                    ActivitySpinner()
                        .padding(.trailing, 2)
                }
                SteadyText(action.text, minimumDwell: 0.4)
                    .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                    .truncationMode(.middle)
                if let since = action.since {
                    ActivityClock(since: since)
                }
            } else {
                Text(Self.styled(ActivitySummary(allSteps)))
                    .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                    .truncationMode(.middle)
            }
            if hasDetails, action == nil || hovering || isExpanded {
                Image(icon: Icons.chevronRight)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(hovering ? Theme.textSecondary : Theme.textTertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .font(Theme.Font.secondary)
        .lineLimit(1)
        .frame(height: Self.height)
    }

    private static func styled(_ summary: ActivitySummary) -> AttributedString {
        var out = AttributedString()
        for (index, part) in summary.parts.enumerated() {
            var text = AttributedString(part.text)
            if part.isProblem { text.foregroundColor = Theme.danger }
            if index > 0 { out.append(AttributedString(", ")) }
            out.append(text)
        }
        return out
    }

    // MARK: - Behind it

    private var details: some View {
        let steps = allSteps
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(steps) { step in
                switch step {
                case .thinking(let turn):
                    ThinkingView(turn: turn, isAlone: steps.count == 1)
                case .tools(let group):
                    ToolTimelineView(group: group, memory: memory)
                case .approval(let item):
                    ApprovalCardView.ResolvedLine(item: item)
                case .notes(let notice):
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(notice.detailLines.enumerated()), id: \.offset) { entry in
                            Text(entry.element)
                                .fixedSize(horizontal: false, vertical: true)
                                .selectableText()
                        }
                    }
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.border).frame(width: 1)
        }
        .padding(.leading, 5)
    }
}

/// A 12 pt accent arc that turns once a second. The angle comes from the
/// clock, so a spinner drawn anew does not start over.
struct ActivitySpinner: View {
    var size: CGFloat = 12
    var tint = Theme.accent

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                arc
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    arc.rotationEffect(.degrees(ProgressRing.angle(at: context.date)))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("Working")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var arc: some View {
        Circle()
            .trim(from: 0, to: 0.7)
            .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .padding(0.75)
    }
}

/// "· 24s" beside a step that has been running for ten seconds or more.
private struct ActivityClock: View {
    var since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            let elapsed = context.date.timeIntervalSince(since)
            if elapsed >= 10 {
                Text("· \(TranscriptFormat.duration(elapsed))")
                    .foregroundStyle(Theme.textTertiary)
                    .monospacedDigit()
                    .fixedSize()
            }
        }
    }
}

// MARK: - Previews

#Preview("Activity") {
    let read = ["services/api/app.py", "services/api/test_app.py", "README.md"].map { path in
        ToolCallItem(callId: path, name: "read_file", arguments: .object(["path": .string(path)]), status: .succeeded, summary: "read 120 lines", durationMs: 4)
    }
    var tests = ToolCallItem(callId: "t", name: "execute_command", arguments: .object(["command": .string("python3 -m unittest")]), status: .succeeded, summary: "python3 -m unittest → exit 0", durationMs: 2_100)
    tests.output = ToolOutput(content: "..............\nRan 14 tests in 0.021s\n\nOK", fullLength: 45, isError: false, tool: "execute_command")
    let failed = ToolCallItem(callId: "f", name: "apply_patch", arguments: .object(["path": .string("services/api/app.py")]), status: .failed, summary: "old_text was not found", durationMs: 3)
    let thinking = AssistantTurn(reasoning: "The server has no middleware.\n\nA limiter can sit at the top of do_GET.", isStreaming: false, thinkingDuration: 4.2)
    return VStack(alignment: .leading, spacing: 14) {
        ActivityView(id: "1", steps: [.thinking(thinking), .tools(ToolGroup(calls: read, terminal: .done))])
        ActivityView(id: "2", steps: [.tools(ToolGroup(calls: [tests], terminal: .done))])
        ActivityView(id: "3", steps: [.tools(ToolGroup(calls: read + [failed], terminal: .done))])
        ActivityView(id: "4", steps: [], action: ActivityAction(text: "Editing services/api/app.py", since: Date().addingTimeInterval(-24)))
    }
    .padding(24)
    .frame(width: 640)
    .background(Theme.canvas)
    .environment(AppState())
}
