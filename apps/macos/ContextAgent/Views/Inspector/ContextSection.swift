import SwiftUI

/// What the chat's last prompt was made of, as one stacked bar over the
/// model's window with a row per part. Hovering a row lights its part of the
/// bar; tooltips have the finer print (shares, counts, the point where the
/// chat is compacted by itself). "…" compacts it now.
struct ContextSection: View {
    @Environment(AppState.self) private var appState
    var chat: ChatState

    @State private var hovered: String?
    @State private var serversExpanded = false

    var body: some View {
        InspectorSection {
            if let stats = chat.contextStats {
                let layout = ContextLayout(stats)
                heading(stats, layout: layout)
                bar(layout)
                ForEach(layout.slices) { slice in
                    if slice.id == "mcp" {
                        serverRows(slice, layout: layout)
                    } else {
                        legendRow(slice, window: layout.window)
                    }
                }
                if stats.compacted {
                    InspectorNote("Older messages were summarized to save space.")
                }
            } else {
                InspectorHeading(title: "Context") { EmptyView() }
                InspectorNote(chat.status.isRunning ? "Waiting for the first step…" : "Shows what fills the model’s context once the chat runs.")
            }
        }
    }

    /// "Context ······ 24K of 1M  …"
    private func heading(_ stats: ContextStats, layout: ContextLayout) -> some View {
        let used = stats.estimatedPromptTokens
        let nearCompaction = used >= layout.compactsAt
        let percent = layout.window > 0 ? Int((Double(used) / Double(layout.window) * 100).rounded()) : 0
        return InspectorHeading(title: "Context") {
            if chat.compacting {
                BrailleSpinner(size: 11, tint: Theme.textSecondary)
                    .accessibilityLabel("Compacting")
            }
            Text(verbatim: "\(InspectorFormat.tokens(used)) of \(InspectorFormat.tokens(stats.contextWindow))")
                .foregroundStyle(nearCompaction ? Theme.warning : Theme.textSecondary)
                .help("\(percent)% used, \(InspectorFormat.tokens(max(0, layout.window - used))) free. Older messages are summarized by themselves at \(InspectorFormat.tokens(layout.compactsAt)).")
                .accessibilityLabel("\(percent) percent used, \(InspectorFormat.tokens(used)) of \(InspectorFormat.tokens(stats.contextWindow)) tokens")
            InspectorMenu(label: "Context options") {
                MenuEntry(chat.compacting ? "Compacting…" : "Compact conversation", icon: "minimize-2") {
                    Task { await appState.compact(chat) }
                }
                .disabled(chat.compacting || !appState.canRewind(chat))
            }
        }
    }

    private func bar(_ layout: ContextLayout) -> some View {
        GeometryReader { geometry in
            let scale = layout.window > 0 ? geometry.size.width / CGFloat(layout.window) : 0
            HStack(spacing: 1) {
                ForEach(layout.slices) { slice in
                    Rectangle()
                        .fill(slice.color)
                        .frame(width: max(2, CGFloat(slice.tokens) * scale - 1))
                        .opacity(hovered == nil || hovered == slice.id ? 1 : 0.3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.12), value: hovered)
        }
        .frame(height: 6)
        .background(Theme.surfaceRaised)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .accessibilityHidden(true)
    }

    private func legendRow(_ slice: ContextLayout.Slice, window: Int, chevron: Bool = false) -> some View {
        let detail = [slice.detail, "\(Self.percent(slice.tokens, of: window)) of the context"].compactMap { $0 }.joined(separator: ", ")
        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(slice.color)
                .frame(width: 8, height: 8)
            Text(slice.label)
                .foregroundStyle(Theme.textSecondary)
            if chevron {
                Image(icon: Icons.chevronRight)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.textTertiary)
                    .rotationEffect(.degrees(serversExpanded ? 90 : 0))
            }
            Spacer(minLength: 8)
            Text(verbatim: InspectorFormat.tokens(slice.tokens))
                .font(.app(size: 12, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .monospacedDigit()
        }
        .font(Theme.Font.caption)
        .lineLimit(1)
        .frame(height: 16)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hovered = slice.id } else if hovered == slice.id { hovered = nil }
        }
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(slice.label): \(InspectorFormat.tokens(slice.tokens)) tokens, \(detail)")
    }

    /// The MCP tools' row opens into one row per server.
    @ViewBuilder
    private func serverRows(_ slice: ContextLayout.Slice, layout: ContextLayout) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { serversExpanded.toggle() }
        } label: {
            legendRow(slice, window: layout.window, chevron: true)
        }
        .buttonStyle(BareButtonStyle())
        .accessibilityValue(serversExpanded ? "expanded" : "collapsed")
        if serversExpanded {
            ForEach(layout.servers, id: \.self) { group in
                HStack(spacing: 8) {
                    Text(verbatim: group.server ?? "")
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(verbatim: InspectorFormat.tokens(group.tokens))
                        .monospacedDigit()
                }
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .frame(height: 16)
                .padding(.leading, 16)
                .help(InspectorFormat.count(group.tools, "tool"))
                .accessibilityElement(children: .combine)
                .transition(.opacity)
            }
        }
    }

    /// 19.4%, <0.1% for a sliver, 0% for nothing.
    private static func percent(_ tokens: Int, of window: Int) -> String {
        guard window > 0, tokens > 0 else { return "0%" }
        let value = Double(tokens) / Double(window) * 100
        return value < 0.1 ? "<0.1%" : String(format: "%.1f%%", value)
    }
}

/// `ContextStats` laid out on the window: the prompt's parts in legend order.
private struct ContextLayout {
    struct Slice: Identifiable {
        var id: String
        var label: String
        var detail: String?
        var tokens: Int
        var color: Color
    }

    let window: Int
    let slices: [Slice]
    let servers: [ToolGroupStats]
    /// The prompt size at which ctx compacts the chat by itself; its default
    /// (75 %) when ctx predates reporting it.
    let compactsAt: Int

    init(_ stats: ContextStats) {
        let count = InspectorFormat.count
        let conversation = Slice(id: "conversation", label: "Conversation", detail: count(stats.conversationMessages, "message"), tokens: stats.conversationTokens, color: .adaptive(light: "#6E76EE", dark: "#8C92FF"))
        let repository = Slice(id: "repository", label: "Repository", detail: "\(count(stats.repositorySnippets, "snippet")), at most \(InspectorFormat.tokens(stats.retrievalBudgetTokens))", tokens: stats.repositoryTokens, color: .adaptive(light: "#2E95D3", dark: "#5DB6EE"))
        let memory = Slice(id: "memory", label: "Memory", detail: count(stats.memoryRecords, "record"), tokens: stats.memoryTokens, color: .adaptive(light: "#1C8C86", dark: "#3DB8AE"))
        let systemColor = Color.adaptive(light: "#3F6F91", dark: "#6F9DC0")
        let servers = stats.toolGroups.filter { $0.server != nil }

        var slices = [conversation, repository]
        var accounted = stats.conversationTokens + stats.repositoryTokens + stats.memoryTokens + stats.stablePrefixTokens
        if stats.systemPromptTokens > 0 || stats.toolTokens > 0 {
            let mcpTokens = servers.reduce(0) { $0 + $1.tokens }
            let builtin = stats.toolGroups.first { $0.server == nil }
            slices += [
                Slice(id: "tools", label: "Tools", detail: builtin.map { count($0.tools, "tool") }, tokens: stats.toolTokens - mcpTokens, color: .adaptive(light: "#23A266", dark: "#5BD497")),
                Slice(id: "mcp", label: "MCP tools", detail: count(servers.count, "server"), tokens: mcpTokens, color: .adaptive(light: "#E08A2E", dark: "#F2AE62")),
                Slice(id: "system", label: "System prompt", tokens: stats.systemPromptTokens, color: systemColor),
                Slice(id: "instructions", label: "Instructions", tokens: stats.instructionsTokens, color: .adaptive(light: "#9B5DE5", dark: "#B98CFF")),
                memory,
            ]
            accounted += stats.instructionsTokens
        } else {
            // Events from before ctx split the stable prefix.
            slices += [Slice(id: "system", label: "System prompt and tools", tokens: stats.stablePrefixTokens, color: systemColor), memory]
        }
        // Retrieval summary, checkpoint and runtime notes around the snippets.
        slices.append(Slice(id: "other", label: "Summaries and notes", tokens: stats.estimatedPromptTokens - accounted, color: .adaptive(light: "#9A9EA6", dark: "#7A7E86")))

        self.slices = slices.filter { $0.tokens > 0 }
        self.servers = servers
        window = max(stats.contextWindow, stats.estimatedPromptTokens)
        compactsAt = stats.compactionThresholdTokens > 0 ? stats.compactionThresholdTokens : stats.contextWindow * 3 / 4
    }
}
