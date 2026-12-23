import SwiftUI

/// The Inspector Run tab: what the selected project and chat are doing, in
/// flat sections. Each section is its own view and reads only its own state,
/// so a token streaming into the chat redraws none of the others.
struct RunTab: View {
    @Environment(AppState.self) private var appState
    @State private var showsBackend = false

    var body: some View {
        Group {
            if let project = appState.selectedProject {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        BackendSection { showsBackend = true }
                        ModelSection(project: project) { showsBackend = true }
                        if let chat = appState.selectedChat {
                            ContextSection(chat: chat)
                        }
                        if project.isGitRepository {
                            ChangesSection(project: project)
                        }
                        if let chat = appState.selectedChat {
                            RunSection(chat: chat, projectModel: project.info.model)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    BackendSection { showsBackend = true }
                    EmptyPlaceholder(systemImage: Icons.info, title: "No project open", subtitle: "Open a project to see its model, context and changes.")
                }
            }
        }
        .rightClickMenu {
            MenuEntry("Backend details…", icon: Icons.remoteHost) { showsBackend = true }
        }
        .sheet(isPresented: $showsBackend) {
            BackendSheet()
                .environment(appState)
        }
    }
}

// MARK: - This run

/// The run in progress, or how the last one ended.
private struct RunSection: View {
    var chat: ChatState
    var projectModel: String

    var body: some View {
        if let progress = chat.status.progress {
            InspectorSection(isLast: true) {
                InspectorHeading(title: "This run") { runningState(progress) }
                // Only this text ticks, not the pane.
                InspectorRow(label: "Time") {
                    TimelineView(.periodic(from: progress.startedAt, by: 1)) { context in
                        Text(verbatim: TranscriptFormat.duration(max(0, context.date.timeIntervalSince(progress.startedAt))))
                    }
                }
                InspectorRow("Steps", "\(progress.step)")
                RunningToolCallsRow(chat: chat)
                usageRows(chat.usage, cost: chat.costUsd)
                modelRow
                if let pending = chat.pendingApproval {
                    InspectorNote(pending.summary, tint: Theme.warning)
                }
                errorNote
            }
        } else {
            ended
        }
    }

    @ViewBuilder
    private var ended: some View {
        let outcome = Self.lastOutcome(in: chat)
        let status = chat.status.finishedStatus ?? outcome?.status
        if let status {
            InspectorSection(isLast: true) {
                InspectorHeading(title: "Last run") {
                    Text(status.label).foregroundStyle(Self.tint(status))
                }
                if let outcome {
                    InspectorRow("Time", TranscriptFormat.durationMs(outcome.durationMs))
                    InspectorRow("Steps", "\(outcome.steps)")
                        .help(InspectorFormat.count(outcome.modelCalls, "model call"))
                    InspectorRow("Tool calls", "\(outcome.toolCalls)")
                    usageRows(outcome.usage, cost: outcome.costUsd)
                    if !outcome.modifiedFiles.isEmpty {
                        InspectorRow("Files changed", "\(outcome.modifiedFiles.count)")
                    }
                } else {
                    usageRows(chat.usage, cost: chat.costUsd)
                }
                modelRow
                errorNote
            }
        } else if chat.lastError != nil {
            InspectorSection(isLast: true) {
                InspectorHeading(title: "Last run") { EmptyView() }
                errorNote
            }
        }
    }

    private func runningState(_ progress: RunProgress) -> some View {
        let state: (String, Color) = chat.cancelRequested ? ("Stopping…", Theme.textSecondary)
            : chat.pendingApproval != nil ? ("Waiting for approval", Theme.warning)
            : chat.pendingQuestion != nil ? ("Waiting for an answer", Theme.warning)
            : ("Running", Theme.accent)
        return Text(state.0)
            .foregroundStyle(state.1)
            .help(progress.state.label)
    }

    @ViewBuilder
    private func usageRows(_ usage: TokenUsage?, cost: Double?) -> some View {
        if let usage {
            InspectorRow("Tokens", InspectorFormat.tokens(usage.total))
                .help(Self.split(usage))
        }
        if let cost {
            InspectorRow("Cost", TranscriptFormat.cost(cost))
        }
    }

    /// Only when the chat runs on another model than the one shown above.
    @ViewBuilder
    private var modelRow: some View {
        if !chat.summary.model.isEmpty, chat.summary.model != projectModel {
            ChatModelRow(model: chat.summary.model)
        }
    }

    @ViewBuilder
    private var errorNote: some View {
        if let error = chat.lastError {
            InspectorNote(error, tint: Theme.danger)
        }
    }

    /// "38K in, 4.1K out, 9K cached"
    private static func split(_ usage: TokenUsage) -> String {
        var parts = ["\(InspectorFormat.tokens(usage.promptTokens)) in", "\(InspectorFormat.tokens(usage.completionTokens)) out"]
        if let cached = usage.cachedPromptTokens, cached > 0 { parts.append("\(InspectorFormat.tokens(cached)) cached") }
        return parts.joined(separator: ", ")
    }

    private static func tint(_ status: TaskStatus) -> Color {
        switch status {
        case .completed, .cancelled: return Theme.textSecondary
        case .blocked: return Theme.warning
        case .failed: return Theme.danger
        }
    }

    /// The outcome of the last message's run; nil when that run left none.
    private static func lastOutcome(in chat: ChatState) -> TaskOutcome? {
        for item in chat.transcript.items.reversed() {
            switch item {
            case .outcome(let item): return item.outcome
            case .user(let turn) where !turn.isSteering && !turn.isRuntime: return nil
            default: continue
            }
        }
        return nil
    }
}

private struct ChatModelRow: View {
    @Environment(AppState.self) private var appState
    var model: String

    var body: some View {
        InspectorRow("Model", appState.modelDisplayName(model))
            .help("This chat started on another model than the project uses now")
    }
}

/// Apart from its section because it follows every tool call of the run.
private struct RunningToolCallsRow: View {
    var chat: ChatState

    private var count: Int {
        var count = (chat.liveTools?.calls.count ?? 0) + (chat.liveAgents?.agents.reduce(0) { $0 + $1.calls.count } ?? 0)
        for item in chat.transcript.items.reversed() {
            switch item {
            case .tools(let group): count += group.calls.count
            case .agents(let group): count += group.agents.reduce(0) { $0 + $1.calls.count }
            case .user(let turn) where !turn.isSteering && !turn.isRuntime: return count
            default: continue
            }
        }
        return count
    }

    var body: some View {
        InspectorRow("Tool calls", "\(count)")
    }
}
