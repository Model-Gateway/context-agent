import SwiftUI
import AppKit

// The plain transcript items: the assistant's markdown message and the muted
// notices, with the helpers they share. Your messages, activity lines,
// approvals and outcomes live in their own files; `TranscriptRow` in
// ChatView.swift dispatches to all of them.

// MARK: - Assistant message

/// The reply: markdown, plain on the page. A hover toolbar (top-right)
/// carries the time and a `CopyButton` for the raw markdown, unless the run's
/// footer right below has them (`OutcomeCardView`); the context menu offers
/// Copy as Markdown / Copy as plain text, and Report for the chat's last
/// reply. What the model thought first is part of the activity line above.
struct AssistantMessageView: View {
    var turn: AssistantTurn
    /// The project of the run; nil hides Report (every message but the chat's
    /// last reply, previews, sub-agent views).
    var projectId: String?
    /// The run's footer follows with Copy and the rest.
    var hasFooter = false

    @Environment(AppState.self) private var appState
    @State private var hovering = false
    @State private var reporting = false

    init(turn: AssistantTurn, projectId: String? = nil, hasFooter: Bool = false) {
        self.turn = turn
        self.projectId = projectId
        self.hasFooter = hasFooter
    }

    var body: some View {
        MarkdownView(turn.text)
            // The whole message width counts as hovered, not only the glyphs:
            // otherwise moving across the blank space towards the toolbar ends
            // the hover and hides the Copy button before it can be clicked.
            .contentShape(Rectangle())
            .overlay(alignment: .topTrailing) {
                if !turn.isStreaming, !hasFooter {
                    // Invisible until hovered, but always in the accessibility
                    // tree so Copy as Markdown is reachable without a mouse.
                    toolbar
                        .opacity(hovering ? 1 : 0)
                        .offset(y: -6)
                }
            }
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
            }
            .rightClickMenu {
                MenuEntry("Copy as Markdown", icon: Icons.copy) { appState.copyToPasteboard(turn.text) }
                MenuEntry("Copy as plain text", icon: Icons.file) { appState.copyToPasteboard(TranscriptPlainText.strip(turn.text)) }
                if turn.canReport(in: projectId, appState: appState) {
                    MenuEntry.divider
                    turn.reportEntry(appState: appState) { reporting = true }
                }
            }
            .popover(isPresented: $reporting, arrowEdge: .bottom) {
                if let projectId {
                    ReportResponsePopover(turn: turn, projectId: projectId)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Assistant, \(TranscriptTime.clock(turn.date))")
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Text(TranscriptTime.clock(turn.date))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .padding(.leading, 6)
            CopyButton(text: turn.text, label: "Copy as Markdown")
        }
        .padding(2)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous))
    }
}

@MainActor
extension AssistantTurn {
    /// A finished answer of a run routed through ModelGateway.
    func canReport(in projectId: String?, appState: AppState) -> Bool {
        projectId != nil && taskId != nil && !isStreaming && !text.isEmpty && appState.gatewayRoutingActive
    }

    func reportEntry(appState: AppState, open: @escaping @MainActor () -> Void) -> MenuEntry {
        let reported = appState.gateway.reportedResponses.contains(reportKey)
        return MenuEntry(reported ? "Response reported" : "Report response…", icon: reported ? "flag-fill" : "flag", action: open)
            .disabled(reported)
    }
}

/// Report's popover: why the response was bad (`ResponseReportReason`) and
/// an optional note. Send files it with `gateway/report`, which counts it
/// against the provider that served the message, and closes on success.
struct ReportResponsePopover: View {
    let turn: AssistantTurn
    let projectId: String

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var reason: ResponseReportReason = .incorrect
    @State private var comment = ""
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Report response")
                    .font(Theme.Font.heading)
                    .foregroundStyle(Theme.textPrimary)
                Text("Covers the whole exchange since your last message. ModelGateway counts it against the provider that served this reply.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("Reason", selection: $reason) {
                ForEach(ResponseReportReason.allCases) { reason in
                    Text(reason.title).tag(reason)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            TextField("What went wrong? (optional)", text: $comment, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .font(Theme.Font.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bar)
                    .keyboardShortcut(.cancelAction)
                Button(sending ? "Sending…" : "Send report") {
                    Task { await send() }
                }
                .buttonStyle(AppButtonStyle(kind: .primary, height: 28))
                .keyboardShortcut(.defaultAction)
                .disabled(sending)
            }
        }
        .padding(16)
        .frame(width: 320)
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let text = String(comment.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        if await appState.reportResponse(projectId: projectId, turn: turn, reason: reason, comment: text) {
            dismiss()
        }
    }
}

// MARK: - Notice

/// Muted 13 pt lines (`textTertiary`); an error is dark, with a red sign. Low-value
/// `detailLines` (task boundary notes, checkpoints) sit behind a disclosure.
struct NoticeView: View {
    var item: NoticeItem
    /// Find-in-chat query; matching runs are highlighted.
    var highlight: String?

    @State private var detailsExpanded = false

    init(item: NoticeItem, highlight: String? = nil) {
        self.item = item
        self.highlight = highlight
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(item.lines.enumerated()), id: \.offset) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if item.isError {
                        Image(icon: Icons.warning)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.danger)
                            .accessibilityLabel("Error")
                    }
                    line(entry.element)
                }
            }
            if !item.detailLines.isEmpty {
                DisclosureRow(isExpanded: $detailsExpanded) {
                    Text(detailsLabel)
                        .font(Self.font)
                        .foregroundStyle(Theme.textTertiary)
                } content: {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(item.detailLines.enumerated()), id: \.offset) { entry in
                            line(entry.element)
                        }
                    }
                    .padding(.leading, 6)
                    .padding(.bottom, 2)
                }
                .padding(.leading, -6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private static let font: Font = Theme.Font.secondary

    private var tint: Color { item.isError ? Theme.textPrimary : Theme.textTertiary }

    /// "2 more notes" under visible lines; with nothing above, the disclosure
    /// is the whole notice and says so.
    private var detailsLabel: String {
        let count = item.detailLines.count
        if item.lines.isEmpty { return "Run notes · \(count)" }
        return "\(count) more note\(count == 1 ? "" : "s")"
    }

    private func line(_ text: String) -> some View {
        Text(TranscriptHighlight.attributed(text, query: highlight))
            .font(Self.font)
            .foregroundStyle(tint)
            .fixedSize(horizontal: false, vertical: true)
            .selectableText()
    }
}

// MARK: - Helpers shared by the transcript views

enum TranscriptTime {
    /// "3:42 PM"
    static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// "Today", "Yesterday", "Oct 12", "Oct 12, 2024".
    static func dayLabel(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// Find-in-chat highlighting for plain text.
enum TranscriptHighlight {
    static let matchOptions: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// `text` with every case-insensitive occurrence of `query` on a `warning` background.
    static func attributed(_ text: String, query: String?) -> AttributedString {
        guard let query, !query.isEmpty else { return AttributedString(text) }
        var result = AttributedString()
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of: query, options: matchOptions, range: cursor..<text.endIndex),
              !range.isEmpty {
            if cursor < range.lowerBound {
                result.append(AttributedString(String(text[cursor..<range.lowerBound])))
            }
            var hit = AttributedString(String(text[range]))
            hit.backgroundColor = Theme.warning.opacity(0.32)
            result.append(hit)
            cursor = range.upperBound
        }
        if cursor < text.endIndex {
            result.append(AttributedString(String(text[cursor...])))
        }
        return result
    }

    /// Number of case-insensitive occurrences of `query` in `text`.
    static func occurrences(of query: String, in text: String) -> Int {
        guard !query.isEmpty else { return 0 }
        var count = 0
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text.range(of: query, options: matchOptions, range: cursor..<text.endIndex),
              !range.isEmpty {
            count += 1
            cursor = range.upperBound
        }
        return count
    }
}

/// "Copy as plain text": a conservative markdown stripper (emphasis, code
/// spans, headings, links, fences, quote markers). Lists keep their markers.
enum TranscriptPlainText {
    static func strip(_ markdown: String) -> String {
        var out: [String] = []
        var inFence = false
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence {
                out.append(line)
                continue
            }
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                out.append("")
                continue
            }
            line = replacing(line, pattern: #"^\s{0,3}#{1,6}\s+"#, with: "")
            line = replacing(line, pattern: #"^\s{0,3}>\s?"#, with: "")
            line = replacing(line, pattern: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1")
            line = replacing(line, pattern: #"`([^`]*)`"#, with: "$1")
            line = replacing(line, pattern: #"\*\*([^*]+)\*\*"#, with: "$1")
            line = replacing(line, pattern: #"__([^_]+)__"#, with: "$1")
            line = replacing(line, pattern: #"(?<![\w*])\*([^*\n]+)\*(?![\w*])"#, with: "$1")
            line = replacing(line, pattern: #"(?<![\w_])_([^_\n]+)_(?![\w_])"#, with: "$1")
            out.append(line)
        }
        return out.joined(separator: "\n")
    }

    private static func replacing(_ text: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }
}

// MARK: - Previews

#Preview("Transcript items") {
    let appState = AppState()
    let user = UserTurn(text: "Fix the failing test in cards.rs and run cargo test to verify", date: Date().addingTimeInterval(-600))
    let runtime = UserTurn(text: "[Context runtime] The previous task was blocked; continuing with the unresolved items.", isRuntime: true)
    let assistant = AssistantTurn(
        text: "The comparator sorted by `created_at` while the fixture only sets `updated_at`.\n\n- Edited `src/cards.rs`\n- Ran `cargo test` (14 passed)\n\n```rust\ncards.sort_by_key(|c| c.updated_at);\n```",
        reasoning: "The failing assertion compares the order of the fixture cards.",
        isStreaming: false,
        isThinking: false,
        step: 3,
        thinkingDuration: 1.2
    )
    let streaming = AssistantTurn(text: "Looking at the failing test now", isStreaming: true, step: 1)
    let notice = NoticeItem(lines: ["Approval mode set to Auto"], detailLines: ["checkpoint: before apply_patch src/cards.rs", "task boundary: continuing task 11"])
    let error = NoticeItem(lines: ["authentication failed: invalid API key"], isError: true)
    return ScrollView {
        VStack(alignment: .leading, spacing: ChatMetrics.spacing) {
            UserMessageView(turn: user, highlight: "cargo")
            UserMessageView(turn: runtime)
            AssistantMessageView(turn: assistant)
            AssistantMessageView(turn: streaming)
            NoticeView(item: notice)
            NoticeView(item: error)
        }
        .padding(24)
        .frame(width: 720)
    }
    .frame(height: 640)
    .background(Theme.canvas)
    .environment(appState)
}
