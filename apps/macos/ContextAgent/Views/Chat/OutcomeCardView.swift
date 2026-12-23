import SwiftUI
import AppKit

/// The end of a run, under its last reply: how it ended when it did not
/// complete, the summary (left out when it repeats that reply,
/// `summaryRepeatsReply`), the files it changed (`ChangesCardView`), what it
/// left open, its checks, and the footer: Copy, Retry, "Opus 5.6 · 42s ·
/// 19.6k tokens" and "…" for the rest.
struct OutcomeCardView: View {
    var item: OutcomeItem
    var chat: ChatState
    var run: RunContext?
    /// The chat's last run, and nothing is running: it can be retried and
    /// its reply reported.
    var isLatest = false

    @Environment(AppState.self) private var appState

    private var outcome: TaskOutcome { item.outcome }

    var body: some View {
        VStack(alignment: .leading, spacing: ChatMetrics.spacing) {
            if outcome.status != .completed {
                ending
            }
            if !summary.isEmpty, !item.summaryRepeatsReply {
                MarkdownView(summary)
            }
            if !outcome.modifiedFiles.isEmpty {
                ChangesCardView(paths: outcome.modifiedFiles, run: run, chat: chat)
            }
            if !outcome.unresolved.isEmpty {
                unresolved
            }
            if !outcome.validation.isEmpty {
                ChecksView(records: outcome.validation)
            }
            // After a failure the row below offers Retry.
            RunFooterView(item: item, chat: chat, run: run, offersRetry: isLatest && outcome.status == .completed, reportProject: isLatest ? chat.projectId : nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task \(outcome.status.label.lowercased())")
    }

    private var ending: some View {
        let (icon, text, tint): (String, String, Color) = switch outcome.status {
        case .completed: (Icons.check, "Done", Theme.textTertiary)
        case .cancelled: (Icons.stopped, "Stopped", Theme.textTertiary)
        case .failed: (Icons.failed, "Failed", Theme.danger)
        case .blocked: (Icons.approval, "Waiting for you", Theme.warning)
        }
        return HStack(spacing: 7) {
            Image(icon: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
        }
        .frame(height: 18)
        .accessibilityElement(children: .combine)
    }

    private var unresolved: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(icon: Icons.warning)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.warning)
                    .accessibilityHidden(true)
                Text("Still open")
                    .font(.app(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
            }
            ForEach(Array(outcome.unresolved.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("•").accessibilityHidden(true)
                    Text(line)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectableText()
                }
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 5)
            }
        }
    }

    private var summary: String {
        outcome.summary.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Checks

/// "Checked with cargo test, passed ›": the commands the run validated its
/// work with; open, how each one ended.
private struct ChecksView: View {
    let records: [ValidationRecord]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isExpanded = false

    private var failed: Int { records.filter { !$0.passed }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text("Checked with \(records.count == 1 ? ToolMetadata.abbreviate(records[0].command, limit: 60) : "\(records.count) commands"), \(Text(verdict).foregroundStyle(failed > 0 ? Theme.danger : Theme.textTertiary))")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Image(icon: Icons.chevronRight)
                        .font(.system(size: 10.5, weight: .medium))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textTertiary)
                .frame(height: ActivityView.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(records.enumerated()), id: \.offset) { _, record in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(icon: record.passed ? Icons.check : Icons.failed)
                                .font(.system(size: 11.5))
                                .foregroundStyle(record.passed ? Theme.success : Theme.danger)
                                .accessibilityLabel(record.passed ? "Passed" : "Failed")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: record.command)
                                    .font(Theme.Font.monoSmall)
                                    .foregroundStyle(Theme.textSecondary)
                                if !record.summary.isEmpty {
                                    Text(verbatim: record.summary)
                                        .font(Theme.Font.caption)
                                        .foregroundStyle(Theme.textTertiary)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .selectableText()
                            Spacer(minLength: 8)
                            Text(TranscriptFormat.durationMs(record.durationMs))
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.textTertiary)
                                .fixedSize()
                        }
                    }
                }
                .padding(.leading, 5)
                .transition(.opacity)
            }
        }
    }

    private var verdict: String {
        if failed == 0 { return "passed" }
        return records.count == 1 ? "failed" : "\(failed) failed"
    }
}

// MARK: - Footer

/// Copy, Retry, "Opus 5.6 · 42s · 19.6k tokens" and "…".
private struct RunFooterView: View {
    let item: OutcomeItem
    let chat: ChatState
    let run: RunContext?
    let offersRetry: Bool
    /// Nil hides Report.
    let reportProject: String?

    @Environment(AppState.self) private var appState
    @State private var copied = false
    @State private var reporting = false

    private var reply: AssistantTurn? { run?.reply }
    /// What Copy copies: the reply, else the summary shown in its place.
    private var text: String { reply?.text ?? item.outcome.summary }

    var body: some View {
        HStack(spacing: 4) {
            if !text.isEmpty {
                button(copied ? Icons.copied : Icons.copy, "Copy as Markdown", tint: copied ? Theme.success : nil, action: copy)
            }
            if offersRetry {
                button(Icons.refresh, "Retry") { Task { await appState.retry(chat: chat) } }
                    .help("Send the last message again")
            }
            Text(facts)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, text.isEmpty && !offersRetry ? 0 : 6)
                .help("Finished \(finished)")
                .accessibilityLabel("\(facts). Finished \(finished)")
            MenuButton(above: true, width: 280) { menu } label: {
                FooterIcon(icon: Icons.more, tint: nil)
            }
            .accessibilityLabel("More about this reply")
            .popover(isPresented: $reporting, arrowEdge: .bottom) {
                if let reply, let reportProject {
                    ReportResponsePopover(turn: reply, projectId: reportProject)
                }
            }
        }
        // The icons are 14 pt drawn, 24 pt to click: line the first one up.
        .padding(.leading, text.isEmpty && !offersRetry ? 0 : -5)
        .padding(.vertical, -4)
        .padding(.bottom, 10)
    }

    private func button(_ icon: String, _ label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) { FooterIcon(icon: icon, tint: tint) }
            .buttonStyle(BareButtonStyle())
            .help(label)
            .accessibilityLabel(label)
    }

    @MenuBuilder private var menu: [MenuEntry] {
        MenuEntry.heading("Finished \(finished)")
        MenuEntry.heading(work)
        MenuEntry.divider
        if let reply {
            MenuEntry("Copy as plain text", icon: Icons.file) { appState.copyToPasteboard(TranscriptPlainText.strip(reply.text)) }
        }
        if let prompt = run?.prompt {
            MenuEntry("Undo this turn…", icon: Icons.undo) { appState.undo(from: prompt, in: chat) }
                .disabled(!prompt.isRewindable || !appState.canRewind(chat))
        }
        if let reply, reply.canReport(in: reportProject, appState: appState) {
            reply.reportEntry(appState: appState) { reporting = true }
        }
    }

    /// "Opus 5.6 · 42s · 19.6k tokens"; the model only while the app knows
    /// which one ran (the history does not say).
    private var facts: String {
        var parts: [String] = []
        if let model = chat.runModels[item.outcome.taskId], !model.isEmpty { parts.append(appState.modelDisplayName(model)) }
        parts.append(TranscriptFormat.durationMs(item.outcome.durationMs))
        if item.outcome.usage.total > 0 { parts.append("\(TranscriptFormat.tokens(item.outcome.usage.total)) tokens") }
        return parts.joined(separator: " · ")
    }

    /// "12 steps · 6 model calls · 18 tool calls · $0.12"
    private var work: String {
        let outcome = item.outcome
        var parts = ["\(outcome.steps) step\(outcome.steps == 1 ? "" : "s")", "\(outcome.modelCalls) model call\(outcome.modelCalls == 1 ? "" : "s")", "\(outcome.toolCalls) tool call\(outcome.toolCalls == 1 ? "" : "s")"]
        if let cost = outcome.costUsd { parts.append(TranscriptFormat.cost(cost)) }
        return parts.joined(separator: " · ")
    }

    private var finished: String { item.date.formatted(date: .abbreviated, time: .shortened) }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.2))
            copied = false
        }
    }
}

private struct FooterIcon: View {
    let icon: String
    let tint: Color?

    @State private var hovering = false

    var body: some View {
        Image(icon: icon)
            .font(.system(size: 11.5))
            .foregroundStyle(tint ?? (hovering ? Theme.textPrimary : Theme.textTertiary))
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

// MARK: - Previews

#Preview("Outcome cards") {
    let summary = SessionSummary(id: "s1", model: "gpt-4.1", mode: "desktop", title: "Fix spacing on cards", createdAt: "2026-10-21T10:00:00Z", updatedAt: "2026-10-21T10:00:00Z", activeTaskId: nil, taskCount: 1, lastStatus: .completed)
    let chat = ChatState(sessionId: "s1", projectId: "p1", summary: summary)
    let usage = TokenUsage(promptTokens: 38_400, completionTokens: 3_700, cachedPromptTokens: 12_000, reasoningTokens: nil, source: .reported)

    let completed = TaskOutcome(
        taskId: "t1",
        status: .completed,
        summary: "Tightened the card spacing to **12 pt** and aligned the chips.\n\n- Updated `CardView.swift`\n- Added a regression test",
        modifiedFiles: ["apps/macos/ContextAgent/Views/Chat/CardView.swift", "crates/agent/src/runtime.rs", "README.md"],
        validation: [ValidationRecord(command: "cargo test", passed: true, exitCode: 0, durationMs: 2_140, summary: "42 passed; 0 failed")],
        unresolved: [],
        steps: 12, modelCalls: 6, toolCalls: 18,
        usage: usage, costUsd: 0.12, durationMs: 372_000
    )
    let blocked = TaskOutcome(
        taskId: "t2",
        status: .blocked,
        summary: "The migration needs a decision before it can continue.",
        modifiedFiles: ["migrations/0004_add_index.sql"],
        validation: [ValidationRecord(command: "cargo clippy", passed: false, exitCode: 101, durationMs: 9_800, summary: "error: unused import")],
        unresolved: ["Which database should the index target?", "The clippy warning in runtime.rs still fails the build"],
        steps: 4, modelCalls: 3, toolCalls: 5,
        usage: usage, costUsd: nil, durationMs: 48_000
    )
    let failed = TaskOutcome(
        taskId: "t3",
        status: .failed,
        summary: "runtime error: authentication failed",
        modifiedFiles: [], validation: [], unresolved: [],
        steps: 1, modelCalls: 1, toolCalls: 0,
        usage: .zero, costUsd: nil, durationMs: 800
    )

    return ScrollView {
        VStack(alignment: .leading, spacing: 28) {
            OutcomeCardView(item: OutcomeItem(outcome: completed, date: Date()), chat: chat)
            OutcomeCardView(item: OutcomeItem(outcome: blocked, date: Date().addingTimeInterval(-3_600)), chat: chat)
            OutcomeCardView(item: OutcomeItem(outcome: failed, date: Date().addingTimeInterval(-86_400)), chat: chat)
        }
        .padding(24)
        .frame(width: 640)
    }
    .frame(height: 900)
    .background(Theme.canvas)
    .environment(AppState())
}
