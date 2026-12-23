import SwiftUI
import AppKit

/// The tool calls of a run, one quiet row each (icon, verb and target, line
/// counts), as they show behind an activity line and in the Inspector's agent
/// view; a last "Stopped" / "Failed" / "Blocked" row when they ended that way.
/// Clicking a row toggles its `ToolOutputView` card. Rows whose target is a
/// path get a context menu.
struct ToolTimelineView: View {
    var group: ToolGroup
    /// Keeps the opened rows while the view comes and goes.
    var memory: ActivityMemory?

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedCalls: Set<String>

    init(group: ToolGroup, memory: ActivityMemory? = nil) {
        self.group = group
        self.memory = memory
        _expandedCalls = State(initialValue: memory.map { $0.calls.intersection(group.calls.map(\.id)) } ?? [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(group.calls) { call in
                ToolRow(call: call, isExpanded: expandedCalls.contains(call.id)) {
                    toggle(call.id)
                } reveal: { path, action in
                    reveal(path: path, action: action)
                }
                .equatable()
                if expandedCalls.contains(call.id) {
                    ToolOutputView(call: call)
                        .padding(.vertical, 6)
                        .transition(.opacity)
                }
            }
            if let terminal = shownTerminal {
                TerminalRow(terminal: terminal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tool timeline, \(group.headline)")
    }

    /// The ending row, only when the group ended other than normally
    /// (stopped, failed, blocked); a finished group shows no "Done" row.
    private var shownTerminal: ToolGroupTerminal? {
        guard let terminal = group.terminal, terminal != .done else { return nil }
        return terminal
    }

    private func toggle(_ callId: String) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            if expandedCalls.contains(callId) {
                expandedCalls.remove(callId)
                memory?.calls.remove(callId)
            } else {
                expandedCalls.insert(callId)
                memory?.calls.insert(callId)
            }
        }
    }

    private func reveal(path: String, action: PathAction) {
        guard let project = appState.selectedProject else { return }
        appState.reveal(path: path, in: project, action: action)
    }
}

// MARK: - Call row

private struct ToolRow: View, Equatable {
    let call: ToolCallItem
    let isExpanded: Bool
    let toggle: () -> Void
    let reveal: (String, PathAction) -> Void

    @State private var hovering = false

    /// A group re-renders on every streamed event and whenever a sibling
    /// toggles; rows whose call did not change keep their body (and the
    /// line-count parse of their arguments).
    static func == (lhs: ToolRow, rhs: ToolRow) -> Bool {
        lhs.call == rhs.call && lhs.isExpanded == rhs.isExpanded
    }

    private var meta: ToolMetadata { ToolMetadata.info(for: call.name) }
    private var isRunning: Bool { call.status == .running }
    private var isFailed: Bool { call.status == .failed }
    private var waitingForApproval: Bool { isRunning && call.approvalRequestId != nil }

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .center, spacing: 8) {
                iconSlot
                VStack(alignment: .leading, spacing: 2) {
                    Text(ToolMetadata.rowLabel(for: call).replacingOccurrences(of: "`", with: ""))
                        .font(Theme.Font.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail {
                        Text(detail.text)
                            .font(Theme.Font.caption)
                            .foregroundStyle(detail.tint)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 12)
                if hovering, !isRunning, let ms = call.durationMs {
                    Text(TranscriptFormat.durationMs(ms))
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .monospacedDigit()
                }
                if let changes {
                    LineCounts(added: changes.added, removed: changes.removed, weight: .regular)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
                .fill(hovering || isExpanded ? Theme.surfaceRaised.opacity(hovering ? 1 : 0.6) : Color.clear)
        )
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
        }
        .timelinePathContextMenu(path: ToolMetadata.pathArgument(for: call), perform: reveal)
        .help(call.summary.isEmpty ? ToolMetadata.rowLabel(for: call) : call.summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
        .accessibilityAddTraits(.isButton)
    }

    /// "+12 −3" for writes and edits; a failed call changed nothing.
    private var changes: (added: Int, removed: Int)? {
        isFailed ? nil : ToolMetadata.lineChanges(for: call)
    }

    /// Second line: "failed · <summary>" for failures, "Waiting for approval" while an approval is pending.
    private var detail: (text: String, tint: Color)? {
        if isFailed {
            let summary = ToolMetadata.abbreviate(call.summary, limit: 160)
            return (summary.isEmpty ? "failed" : "failed · \(summary)", Theme.danger)
        }
        if waitingForApproval {
            return ("Waiting for approval", Theme.warning)
        }
        return nil
    }

    private var iconSlot: some View {
        Group {
            if isRunning, !waitingForApproval {
                ActivitySpinner()
            } else {
                Image(icon: waitingForApproval ? Icons.approval : meta.icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(isFailed ? Theme.danger : waitingForApproval ? Theme.warning : Theme.textTertiary)
            }
        }
        .frame(width: 18, height: 18)
        .accessibilityHidden(true)
    }

    private var accessibilityText: String {
        let status: String
        switch call.status {
        case .running: status = waitingForApproval ? "waiting for approval" : "running"
        case .succeeded: status = "succeeded"
        case .failed: status = "failed"
        }
        let lines = changes.map { ", \($0.added) lines added, \($0.removed) removed" } ?? ""
        return "\(ToolMetadata.rowLabel(for: call))\(lines), \(meta.category.rawValue), \(status)"
    }
}

// MARK: - Terminal row

private struct TerminalRow: View {
    let terminal: ToolGroupTerminal

    var body: some View {
        HStack(spacing: 8) {
            Image(icon: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)
            Text(label)
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tools \(label.lowercased())")
    }

    private var label: String {
        switch terminal {
        case .done: return "Done"
        case .stopped: return "Stopped"
        case .failed: return "Failed"
        case .blocked: return "Blocked"
        }
    }

    private var icon: String {
        switch terminal {
        case .done: return Icons.check
        case .stopped: return Icons.stopped
        case .failed: return Icons.failed
        case .blocked: return Icons.approval
        }
    }

    private var tint: Color {
        switch terminal {
        case .done: return Theme.textSecondary
        case .stopped: return Theme.textSecondary
        case .failed: return Theme.danger
        case .blocked: return Theme.warning
        }
    }
}

// MARK: - Path context menu

private extension View {
    @ViewBuilder
    func timelinePathContextMenu(path: String?, perform: @escaping (String, PathAction) -> Void) -> some View {
        if let path {
            rightClickMenu {
                MenuEntry("Show in Changes", icon: Icons.changes) { perform(path, .showInChanges) }
                MenuEntry("Open in Editor", icon: Icons.editor) { perform(path, .openInEditor) }
                MenuEntry("Reveal in Finder", icon: Icons.reveal) { perform(path, .revealInFinder) }
                MenuEntry("Open in default app", icon: Icons.openFull) { perform(path, .openWithEditor) }
                MenuEntry.divider
                MenuEntry("Copy path", icon: Icons.copy) { perform(path, .copyPath) }
            }
        } else {
            self
        }
    }
}

// MARK: - Previews

#Preview("Tool timeline") {
    let json = "{\n  \"taskId\": \"11\",\n  \"status\": \"completed\"\n}"
    var calls: [ToolCallItem] = []

    var command = ToolCallItem(callId: "call_1", name: "execute_command", arguments: .object(["command": .string("cargo test")]))
    command.status = .succeeded
    command.summary = "exit 0"
    command.durationMs = 2_140
    command.output = ToolOutput(content: json, fullLength: json.count, isError: false, tool: "execute_command")
    calls.append(command)

    var read = ToolCallItem(callId: "call_2", name: "read_file", arguments: .object(["path": .string("src/app.rs")]))
    read.status = .succeeded
    read.summary = "read 120 lines"
    read.durationMs = 4
    read.output = ToolOutput(content: "1: fn main() {\n2:     println!(\"hi\");\n3: }", fullLength: 40, isError: false, tool: "read_file")
    calls.append(read)

    var patch = ToolCallItem(callId: "call_3", name: "apply_patch", arguments: .object([
        "path": .string("src/app.rs"),
        "edits": .array([.object(["old_text": .string("let x = 1;"), "new_text": .string("let x = 2;")])]),
    ]))
    patch.status = .failed
    patch.summary = "old_text was not found in the current file"
    patch.durationMs = 3
    patch.output = ToolOutput(content: "apply_patch on src/app.rs failed: edit 1: old_text was not found in the current file.", fullLength: 90, isError: true, tool: "apply_patch")
    calls.append(patch)

    var write = ToolCallItem(callId: "call_5", name: "write_file", arguments: .object([
        "path": .string("docs/notes.md"),
        "content": .string("# Notes\n\nFirst line.\nSecond line.\n"),
    ]))
    write.status = .succeeded
    write.summary = "created docs/notes.md"
    write.durationMs = 2
    calls.append(write)

    var search = ToolCallItem(callId: "call_4", name: "search_code", arguments: .object(["query": .string("fn handle_event")]))
    search.status = .running
    calls.append(search)

    var finished = ToolGroup(startedAt: Date().addingTimeInterval(-372))
    finished.calls = calls.map { call in
        var done = call
        if done.status == .running { done.status = .succeeded; done.summary = "3 matches"; done.durationMs = 12 }
        return done
    }
    finished.filesChanged = ["src/app.rs", "src/lib.rs", "README.md", "Cargo.toml", "docs/cli.md"]
    finished.commandsRun = 2
    finished.terminal = .done
    finished.endedAt = Date()

    var running = ToolGroup(startedAt: Date().addingTimeInterval(-42))
    running.calls = calls
    running.commandsRun = 1

    return ScrollView {
        VStack(alignment: .leading, spacing: 32) {
            ToolTimelineView(group: finished)
            ToolTimelineView(group: running)
        }
        .padding(24)
        .frame(width: 640)
    }
    .frame(height: 760)
    .background(Theme.canvas)
    .environment(AppState())
}
