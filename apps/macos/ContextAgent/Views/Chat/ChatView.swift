import SwiftUI
import AppKit

// One chat: the committed transcript (rows of `TranscriptLayout`, day
// separators), the live turn, auto-follow with a "Jump to latest" pill, the
// ⌘F find bar, the model-mismatch notice, the Retry / Continue action row and
// the composer dock at the bottom.

/// One chat session: the transcript fills the pane and the composer dock
/// floats over its end.
struct ChatView: View {
    var chat: ChatState

    /// Posting this notification (AppCommands ⌘F) opens the find bar of the visible chat.
    static let findNotification = Notification.Name("ContextAgent.findInChat")

    @Environment(AppState.self) private var appState
    @State private var findVisible = false
    @State private var findQuery = ""
    @State private var findCursor = 0
    /// How much of the pane's bottom the dock covers.
    @State private var dockHeight: CGFloat = 152

    init(chat: ChatState) {
        self.chat = chat
    }

    var body: some View {
        @Bindable var appState = appState
        let matches = currentMatches
        VStack(spacing: 0) {
            if findVisible {
                FindBar(
                    query: $findQuery,
                    matchCount: matches.count,
                    cursor: clampedCursor(matches.count),
                    onPrevious: { step(-1, count: matches.count) },
                    onNext: { step(1, count: matches.count) },
                    onClose: closeFind
                )
            }
            ZStack(alignment: .bottom) {
                TranscriptPane(
                    chat: chat,
                    dockHeight: dockHeight,
                    findQuery: findVisible ? trimmedQuery : "",
                    currentMatch: matches.isEmpty ? nil : matches[clampedCursor(matches.count)]
                )
                .id(chat.sessionId)
                ComposerDock(chat: chat)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockHeight = $0 }
            }
        }
        .environment(\.fileReferences, fileReferences)
        .background(Theme.canvas)
        .background(hiddenShortcuts)
        .sheet(item: $appState.rewindRequest) { request in
            RewindSheet(request: request)
                .environment(appState)
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.findNotification)) { _ in showFind() }
        .onChange(of: findQuery) { _, _ in findCursor = 0 }
        .onChange(of: chat.sessionId) { _, _ in closeFind() }
    }

    /// File names in the transcript resolve against the chat's project
    /// (and its changed files) and open through `AppState.reveal`.
    private var fileReferences: FileReferenceContext? {
        guard let project = appState.project(for: chat.projectId) else { return nil }
        return FileReferenceContext(
            root: project.root,
            changedPaths: { project.gitStatus?.files.map(\.path) ?? [] },
            perform: { [appState] path, action in appState.reveal(path: path, in: project, action: action) }
        )
    }

    // MARK: Find

    private var trimmedQuery: String {
        findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentMatches: [FindMatch] {
        guard findVisible else { return [] }
        return FindMatch.all(in: chat.transcript.items, query: trimmedQuery)
    }

    private func clampedCursor(_ count: Int) -> Int {
        guard count > 0 else { return 0 }
        return ((findCursor % count) + count) % count
    }

    private func step(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        findCursor = ((clampedCursor(count) + delta) % count + count) % count
    }

    private func showFind() {
        findVisible = true
    }

    private func closeFind() {
        findVisible = false
        findCursor = 0
    }

    /// ⌘G / ⌘⇧G cycle the matches while the find bar is open. ⌘F itself is
    /// AppCommands' (it posts `findNotification`).
    private var hiddenShortcuts: some View {
        Group {
            if findVisible {
                Button("Next match") { step(1, count: currentMatches.count) }
                    .keyboardShortcut("g", modifiers: .command)
                Button("Previous match") { step(-1, count: currentMatches.count) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

// MARK: - Transcript rows

/// Draws one `TranscriptEntry`: an activity line, or the view of its item.
/// Equatable: every event of a run makes the rows anew, and only the ones it
/// changed are drawn again (unchanged texts and arrays share their storage,
/// so comparing them costs next to nothing).
struct TranscriptRow: View, Equatable {
    var entry: TranscriptEntry
    /// The items the entry stands for.
    var items: [TranscriptItem]
    var chat: ChatState
    /// The run an outcome belongs to.
    var run: RunContext?
    /// Find-in-chat query (empty when the find bar is closed).
    var findQuery = ""
    /// The find cursor points at one of the items.
    var isCurrentMatch = false
    /// True for the chat's last reply while nothing runs: it can be reported.
    var isReportable = false
    /// The reply's Copy, Retry and "…" follow in the run's footer.
    var hasFooter = false
    /// The chat's last outcome while nothing runs. Only that row hears about
    /// a run starting or ending: the others need no new drawing.
    var isLatest = false
    var memory: ActivityMemory?

    nonisolated static func == (lhs: TranscriptRow, rhs: TranscriptRow) -> Bool {
        lhs.entry == rhs.entry && lhs.chat === rhs.chat && lhs.isCurrentMatch == rhs.isCurrentMatch && lhs.isReportable == rhs.isReportable
            && lhs.hasFooter == rhs.hasFooter && lhs.isLatest == rhs.isLatest && lhs.findQuery == rhs.findQuery && lhs.run == rhs.run && lhs.items == rhs.items
    }

    var body: some View {
        content
            .overlay {
                if isCurrentMatch {
                    RoundedRectangle(cornerRadius: Theme.Metrics.radius, style: .continuous)
                        .strokeBorder(Theme.accent, lineWidth: 1.5)
                        .padding(-6)
                        .allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder private var content: some View {
        if entry.isActivity {
            let steps = items.compactMap(ActivityStep.init)
            ActivityView(id: entry.id, steps: steps, action: Self.waiting(steps), isCurrentMatch: isCurrentMatch, memory: memory)
                .equatable()
        } else if let item = items.first {
            switch item {
            case .user(let turn):
                UserMessageView(turn: turn, highlight: highlight, chat: chat)
            case .assistant(let turn):
                AssistantMessageView(turn: turn, projectId: isReportable ? chat.projectId : nil, hasFooter: hasFooter)
            case .tools(let group):
                ToolTimelineView(group: group)
            case .agents(let group):
                AgentTimelineView(group: group)
            case .approval(let approval):
                ApprovalCardView(item: approval, chat: chat)
            case .outcome(let outcome):
                OutcomeCardView(item: outcome, chat: chat, run: run, isLatest: isLatest)
            case .notice(let notice):
                NoticeView(item: notice, highlight: highlight)
            }
        }
    }

    /// The line above an open approval card says what it is held up by.
    private static func waiting(_ steps: [ActivityStep]) -> ActivityAction? {
        let held = steps.contains { step in
            guard case .tools(let group) = step else { return false }
            return group.calls.contains { $0.status == .running && $0.approvalRequestId != nil }
        }
        return held ? ActivityAction(text: "Waiting for approval", isWorking: false) : nil
    }

    private var highlight: String? {
        findQuery.isEmpty ? nil : findQuery
    }
}

/// The end of the running turn: the latest activity line with what the agent
/// is doing, then the text it is writing. Each piece keeps its place when it
/// is committed: the line and the text move into the rows above as they are,
/// and the next action (or the finished run's footer) follows where
/// "Writing" was. `onGrow` fires whenever the content grows so the pane can
/// keep following.
struct LiveTurnView: View {
    var chat: ChatState
    /// The committed steps of the activity still going on (`TranscriptLayout.tail`).
    var tail: [ActivityStep]
    var memory: ActivityMemory?
    var onGrow: (() -> Void)?

    init(chat: ChatState, tail: [ActivityStep] = [], memory: ActivityMemory? = nil, onGrow: (() -> Void)? = nil) {
        self.chat = chat
        self.tail = tail
        self.memory = memory
        self.onGrow = onGrow
    }

    var body: some View {
        let tools = chat.liveTools.flatMap { $0.calls.isEmpty ? nil : $0 }
        let thinking = liveThinking
        let writing = chat.live.flatMap { $0.text.isEmpty ? nil : $0 }
        // Run notes alone wait for the work they belong to (`TranscriptLayout`).
        let hasSteps = tail.contains { !$0.isNotes } || tools != nil || thinking != nil
        let action = action(tools: tools)
        let agents = chat.liveAgents.flatMap { $0.agents.isEmpty ? nil : $0 }
        // Below a message or the agents a line of its own says what goes on.
        let actionBelow = writing != nil
        VStack(alignment: .leading, spacing: ChatMetrics.spacing) {
            if hasSteps || (action != nil && !actionBelow) {
                let id = activityId(tools: tools, thinking: thinking)
                ActivityView(id: id, steps: tail, liveTools: tools, liveThinking: thinking, action: actionBelow ? nil : action, memory: memory)
                    .equatable()
                    .id(id)
            }
            if let writing {
                AssistantMessageView(turn: writing)
            }
            if let agents {
                AgentTimelineView(group: agents)
            }
            if actionBelow, let action {
                ActivityView(id: "activity-writing", steps: [], action: action)
                    .equatable()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: growth) { _, _ in onGrow?() }
    }

    /// The reasoning alone: the text streaming after it must not count as a
    /// change of the activity line.
    private var liveThinking: AssistantTurn? {
        guard var turn = chat.live, !turn.reasoning.isEmpty else { return nil }
        turn.text = ""
        return turn
    }

    private func activityId(tools: ToolGroup?, thinking: AssistantTurn?) -> String {
        if let step = tail.first(where: { !$0.isNotes }) { return ActivityStep.activityId(step.id) }
        return ActivityStep.activityId(tools?.id ?? thinking?.id ?? "next")
    }

    private struct Growth: Equatable {
        var text: Int
        var reasoning: Int
        var calls: Int
        var running: Int
        var thinking: Bool
        var agentCalls: Int
    }

    private var growth: Growth {
        Growth(
            text: chat.live?.text.utf8.count ?? 0,
            reasoning: chat.live?.reasoning.utf8.count ?? 0,
            calls: chat.liveTools?.calls.count ?? 0,
            running: chat.liveTools?.runningCount ?? 0,
            thinking: chat.live?.isThinking ?? false,
            agentCalls: chat.liveAgents?.agents.reduce(0) { $0 + $1.calls.count } ?? 0
        )
    }

    /// What the agent is doing: the running call, "Thinking", "Writing" or
    /// the run's state. Nil while it waits for the user, or for agents whose
    /// own rows say so.
    private func action(tools: ToolGroup?) -> ActivityAction? {
        guard let progress = chat.status.progress, chat.pendingApproval == nil, chat.pendingQuestion == nil else { return nil }
        if let live = chat.live, !live.text.isEmpty { return ActivityAction(text: "Writing") }
        if let call = runningCall(tools) {
            return ActivityAction(text: ToolMetadata.rowLabel(for: call).replacingOccurrences(of: "`", with: ""), since: call.startedAt)
        }
        if let live = chat.live, live.isThinking { return ActivityAction(text: "Thinking", since: live.thinkingStarted) }
        if let agents = chat.liveAgents, agents.runningCount > 0 { return nil }
        return ActivityAction(text: progress.state.label)
    }

    /// The call in progress; one that only waits for agents is told by their card.
    private func runningCall(_ tools: ToolGroup?) -> ToolCallItem? {
        let agentsRun = (chat.liveAgents?.runningCount ?? 0) > 0
        func current(_ group: ToolGroup) -> ToolCallItem? {
            group.calls.last { $0.status == .running && !(agentsRun && ($0.name == "spawn_agents" || $0.name == "wait_agents")) }
        }
        if let call = tools.flatMap(current) { return call }
        for step in tail.reversed() {
            if case .tools(let group) = step, let call = current(group) { return call }
        }
        return nil
    }
}

// MARK: - Transcript pane

private struct TranscriptPane: View {
    var chat: ChatState
    /// The composer dock floats over this much of the pane's bottom; the
    /// content ends with as much room, so the newest row stops above it.
    var dockHeight: CGFloat
    var findQuery: String
    var currentMatch: FindMatch?

    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var follow = FollowState()
    @State private var mismatchDismissed = false
    @Environment(\.isCompactChat) private var isCompact
    /// The committed rows loaded into views: the newest 20 when the chat
    /// opens, 20 more each time the user scrolls up to them, at most 60
    /// (`TailWindow`). Rows, not items: a long run can be one activity line.
    @State private var window: TailWindow
    @State private var memory = ActivityMemory()
    /// The loaded rows' height plus one row spacing per row.
    @State private var rows = MeasuredRows()

    init(chat: ChatState, dockHeight: CGFloat, findQuery: String, currentMatch: FindMatch?) {
        self.chat = chat
        self.dockHeight = dockHeight
        self.findQuery = findQuery
        self.currentMatch = currentMatch
        _window = State(initialValue: TailWindow(count: TranscriptLayout(items: chat.transcript.items, isRunning: chat.status.isRunning).entries.count, page: 20, limit: 60))
    }

    private static let bottomId = "transcript-bottom"
    private static let gapAboveDock: CGFloat = 22

    /// Unloaded messages, while the user scrolls to them: exchanges of
    /// varied shapes, 140 pt plus the space between.
    private static let skeletonExchangeHeight: CGFloat = 160
    private static let skeletonShapes: [(question: CGFloat, reply: [CGFloat])] = [
        (0.42, [1, 0.94, 0.62]), (0.3, [0.97, 1, 0.88, 0.4]), (0.55, [0.9, 0.7]), (0.36, [1, 0.96, 0.8, 0.92, 0.5]),
    ]

    private static func skeletonExchange(_ index: Int) -> some View {
        let shape = skeletonShapes[index % skeletonShapes.count]
        return TranscriptSkeleton.Exchange(question: shape.question, reply: shape.reply)
            .padding(.vertical, 10)
    }
    private static let scrollSpace = "transcript-scroll"

    var body: some View {
        let items = chat.transcript.items
        let layout = TranscriptLayout(items: items, isRunning: chat.status.isRunning)
        let count = layout.entries.count
        GeometryReader { outer in
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    // No spacing: the empty space of unloaded rows has theirs
                    // in it, every other piece brings its own.
                    VStack(alignment: .leading, spacing: 0) {
                        // Committed rows are windowed: only the newest ones
                        // are loaded (more as the user scrolls up, the
                        // oldest or newest unloaded past 60, `TailWindow`)
                        // and the others stand as empty space at the average
                        // row height, so a long chat costs what a short one
                        // does on every streamed update and the scroller
                        // stays the size of the whole chat. Not lazy: the
                        // window keeps the row count small, and rows measured
                        // exactly let the scroll view keep the visible rows
                        // in place as items load and unload above or below
                        // them (a lazy stack anchors on estimated heights and
                        // jumps).
                        let range = window.range(count: count)
                        header
                        TailWindowSpacer(height: window.spacerAbove, rowsEdge: .bottom, placeholderRowHeight: Self.skeletonExchangeHeight, placeholder: Self.skeletonExchange)
                        VStack(alignment: .leading, spacing: ChatMetrics.spacing) {
                            TranscriptRows(
                                items: items,
                                entries: layout.entries,
                                range: range,
                                chat: chat,
                                findQuery: findQuery,
                                currentMatchId: currentMatch.flatMap { entryId(of: $0, in: layout) },
                                isRunning: chat.status.isRunning,
                                root: appState.project(for: chat.projectId)?.root ?? "",
                                memory: memory
                            )
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            rows = MeasuredRows(height: height + ChatMetrics.spacing, count: range.count)
                        }
                        TailWindowSpacer(height: window.spacerBelow(count: count), rowsEdge: .top, placeholderRowHeight: Self.skeletonExchangeHeight, placeholder: Self.skeletonExchange)
                        if chat.status.isRunning {
                            LiveTurnView(chat: chat, tail: layout.tail.compactMap { ActivityStep(items[$0]) }, memory: memory) { followIfNeeded(proxy) }
                                .padding(.top, ChatMetrics.spacing)
                        }
                        if showActionRow {
                            ActionRow(chat: chat)
                                .padding(.top, ChatMetrics.spacing)
                        }
                        // Part of the bottom row, so that scrolling to it
                        // brings the newest text above the dock.
                        Color.clear
                            .frame(height: dockHeight + Self.gapAboveDock)
                            .id(Self.bottomId)
                    }
                    .padding(.horizontal, ChatMetrics.margin(compact: isCompact))
                    .padding(.top, isCompact ? 16 : 28)
                    .frame(maxWidth: Theme.Metrics.contentMaxWidth + 2 * ChatMetrics.margin(compact: isCompact))
                    .frame(maxWidth: .infinity)
                    // Content growth (a card expanding in place, streamed
                    // text) and scrolling both move the content's bottom
                    // edge in the scroll space; that edge decides whether
                    // the "Jump to latest" pill shows.
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named(Self.scrollSpace)).maxY
                    } action: { maxY in
                        follow.update(contentMaxY: maxY, viewport: outer.size.height)
                    }
                    // Loaded history (and rows that size in after the first
                    // pass) grows the content after the count-change scroll
                    // already ran against the old height: keep the bottom in
                    // view while following. Scrolling away (wheel, scroller,
                    // trackpad) or jumping to a find match stops following
                    // first, so lazy rows measuring in leave the view alone.
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.height
                    } action: { _ in
                        if follow.followLatest { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
                    }
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .tailWindow($window, count: count, rows: rows, followsBottom: follow.followLatest)
                .onChange(of: window.followsTail, initial: true) { _, atTail in follow.windowAtTail = atTail }
                .coordinateSpace(name: Self.scrollSpace)
                .onChange(of: outer.size.height) { _, height in
                    follow.update(viewport: height)
                }
                .onChange(of: chat.transcript.count) { _, _ in
                    if follow.followLatest { scrollToBottom(proxy, animated: false, settle: true) }
                }
                .onChange(of: chat.status.isRunning) { _, running in
                    if running { scrollToBottom(proxy, animated: true, settle: true) }
                }
                .onChange(of: currentMatch) { _, match in
                    guard let match, let index = chat.transcript.items.firstIndex(where: { $0.id == match.itemId }) else { return }
                    let layout = TranscriptLayout(items: chat.transcript.items, isRunning: chat.status.isRunning)
                    follow.stop()
                    guard let row = layout.entryIndex(ofItem: index) else {
                        // Part of the work still going on, below the rows.
                        proxy.scrollTo(Self.bottomId, anchor: .bottom)
                        return
                    }
                    let id = layout.entries[row].id
                    // A match outside the loaded rows loads a page around it first.
                    if !window.range(count: layout.entries.count).contains(row) {
                        window.reveal(row, count: layout.entries.count)
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(34))
                            proxy.scrollTo(id, anchor: matchAnchor(outer.size.height))
                        }
                    } else {
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: matchAnchor(outer.size.height)) }
                    }
                }
                .onChange(of: outer.frame(in: .global)) { _, frame in
                    follow.paneFrame = frame
                }
                .onAppear {
                    follow.paneFrame = outer.frame(in: .global)
                    follow.installMonitor()
                    scrollToBottom(proxy, animated: false, settle: true)
                }
                .onDisappear { follow.removeMonitor() }
                .overlay(alignment: .bottom) {
                    if !follow.atBottom {
                        JumpToLatestPill { scrollToBottom(proxy, animated: true, settle: true) }
                            .padding(.bottom, dockHeight + 12)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: follow.atBottom)
            }
        }
    }

    /// The middle of what the dock leaves visible.
    private func matchAnchor(_ height: CGFloat) -> UnitPoint {
        UnitPoint(x: 0.5, y: height > dockHeight ? (height - dockHeight) / height / 2 : 0.5)
    }

    /// The row a find match is in.
    private func entryId(of match: FindMatch, in layout: TranscriptLayout) -> String? {
        guard let index = chat.transcript.items.firstIndex(where: { $0.id == match.itemId }) else { return nil }
        return layout.entryIndex(ofItem: index).map { layout.entries[$0].id }
    }

    // MARK: Pieces

    @ViewBuilder private var header: some View {
        if chat.status == .loadingHistory {
            TranscriptSkeleton()
                .padding(.bottom, 28)
        }
        if let error = chat.historyError {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(icon: Icons.warning)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.danger)
                    .accessibilityHidden(true)
                Text("Could not load history: \(error)")
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableText()
                Spacer(minLength: 8)
                Button("Retry") {
                    let id = chat.sessionId
                    Task { await appState.select(session: id) }
                }
                .buttonStyle(.bar)
            }
            .padding(.bottom, ChatMetrics.spacing)
        }
        if let mismatch = modelMismatch, !mismatchDismissed {
            ModelMismatchNotice(sessionModel: appState.modelDisplayName(mismatch.session), projectModel: appState.modelDisplayName(mismatch.project)) {
                withAnimation(.easeOut(duration: 0.15)) { mismatchDismissed = true }
            }
            .padding(.bottom, ChatMetrics.spacing)
        }
    }

    /// "This chat was started with X; new messages use Y" when they differ.
    private var modelMismatch: (session: String, project: String)? {
        let sessionModel = chat.summary.model.trimmingCharacters(in: .whitespaces)
        guard !sessionModel.isEmpty,
              let projectModel = appState.project(for: chat.projectId)?.info.model,
              !projectModel.isEmpty,
              projectModel != sessionModel else { return nil }
        return (sessionModel, projectModel)
    }

    /// Retry / Continue / Open Settings after a failed, cancelled or blocked run.
    private var showActionRow: Bool {
        if chat.status.isRunning || chat.status == .loadingHistory { return false }
        if chat.lastError != nil { return true }
        if case .finished(let status) = chat.status, status != .completed { return true }
        return false
    }

    // MARK: Scrolling

    private func followIfNeeded(_ proxy: ScrollViewProxy) {
        guard follow.followLatest else { return }
        proxy.scrollTo(Self.bottomId, anchor: .bottom)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool, settle: Bool) {
        follow.resume()
        // Scrolled up past the newest items: load the newest page again.
        if !window.followsTail { window.reset(count: TranscriptLayout(items: chat.transcript.items, isRunning: chat.status.isRunning).entries.count) }
        if animated {
            withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.bottomId, anchor: .bottom) }
        } else {
            proxy.scrollTo(Self.bottomId, anchor: .bottom)
        }
        guard settle else { return }
        // Rows can size in after the first pass: settle once layout has caught up.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard follow.followLatest else { return }
            proxy.scrollTo(Self.bottomId, anchor: .bottom)
        }
    }
}

/// The committed rows, each under its day separator when the calendar day
/// changes. A view of its own so that what only the pane reads (follow state,
/// the header's app state) does not rebuild every row.
private struct TranscriptRows: View {
    var items: [TranscriptItem]
    var entries: [TranscriptEntry]
    /// The loaded slice of `entries`.
    var range: Range<Int>
    var chat: ChatState
    var findQuery: String
    var currentMatchId: String?
    var isRunning: Bool
    /// The project's folder: tool calls may name files by full path.
    var root: String
    var memory: ActivityMemory

    var body: some View {
        let reportableId = isRunning ? nil : chat.transcript.lastReplyId
        ForEach(rows) { row in
            VStack(alignment: .leading, spacing: ChatMetrics.spacing) {
                if let label = row.separator {
                    DaySeparator(label: label)
                }
                let run = runContext(row.entry)
                TranscriptRow(
                    entry: row.entry,
                    items: row.entry.indices.map { items[$0] },
                    chat: chat,
                    run: run,
                    findQuery: findQuery,
                    isCurrentMatch: currentMatchId == row.id,
                    isReportable: reportableId == row.id,
                    hasFooter: row.hasFooter,
                    isLatest: run?.isLast == true && !isRunning,
                    memory: memory
                )
                .equatable()
            }
            .id(row.id)
        }
    }

    private struct Row: Identifiable {
        var entry: TranscriptEntry
        var separator: String?
        var hasFooter = false
        var id: String { entry.id }
    }

    /// A centred day label before the first row (unless today) and whenever the calendar day changes.
    private var rows: [Row] {
        let calendar = Calendar.current
        func date(_ index: Int) -> Date { items[entries[index].indices[0]].date }
        var previous: Date? = range.lowerBound > 0 ? date(range.lowerBound - 1) : nil
        return range.map { index in
            let date = date(index)
            let separator: String?
            if let previous {
                separator = calendar.isDate(previous, inSameDayAs: date) ? nil : TranscriptTime.dayLabel(date)
            } else {
                separator = calendar.isDateInToday(date) ? nil : TranscriptTime.dayLabel(date)
            }
            previous = date
            var hasFooter = false
            if index + 1 < entries.count, case .outcome = items[entries[index + 1].indices[0]] { hasFooter = true }
            return Row(entry: entries[index], separator: separator, hasFooter: hasFooter)
        }
    }

    private func runContext(_ entry: TranscriptEntry) -> RunContext? {
        guard let index = entry.indices.first, case .outcome = items[index] else { return nil }
        return RunContext(items: items, outcomeAt: index, root: root, memory: memory)
    }
}

/// Auto-follow state. The user's intent to leave the bottom is read from
/// scroll-wheel events over the pane and from live scrolls of its scroll
/// view (dragging the scroller, a trackpad gesture); content growth alone
/// never disables following, and reaching the bottom again re-enables it.
@MainActor
@Observable
private final class FollowState {
    var followLatest = true
    var atBottom = true
    /// Whether the loaded items reach the newest one (`TailWindow`): the
    /// bottom of a window that stops short of it is not the latest.
    @ObservationIgnored var windowAtTail = true {
        didSet { if windowAtTail != oldValue { evaluate() } }
    }
    @ObservationIgnored var paneFrame: CGRect = .zero
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var liveScrollObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var contentMaxY: CGFloat = 0
    @ObservationIgnored private var viewport: CGFloat = 0
    /// The user's last scroll went towards earlier content: being near the
    /// bottom then (on the way up, or as content shrinks) does not mean
    /// they want to follow again. A scroll down, or a gesture ending at the
    /// bottom, clears it.
    @ObservationIgnored private var leftBottom = false
    /// The transcript's scroll view is in a live scroll (a scroller drag, a
    /// trackpad gesture with its momentum).
    @ObservationIgnored private weak var liveScrollView: NSScrollView?

    /// The content's bottom edge in the scroll space and the viewport height.
    func update(contentMaxY: CGFloat, viewport: CGFloat) {
        self.contentMaxY = contentMaxY
        self.viewport = viewport
        evaluate()
    }

    func update(viewport: CGFloat) {
        self.viewport = viewport
        evaluate()
    }

    /// A find match away from the bottom.
    func stop() {
        leftBottom = true
        followLatest = false
    }

    /// Following again (Jump to latest, a new run): the user asked for the bottom.
    func resume() {
        leftBottom = false
        followLatest = true
    }

    /// Reaching the bottom re-enables following, unless the user is
    /// scrolling or last scrolled up: a gesture that starts at the bottom
    /// spends its first frames within reach of it, and re-enabling there
    /// would pull the view back down on the next streamed line.
    private func evaluate() {
        let near = windowAtTail && contentMaxY - viewport < 48
        if near != atBottom { atBottom = near }
        if near, !followLatest, !leftBottom, liveScrollView == nil { followLatest = true }
    }

    func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.userScrolled(event)
            return event
        }
        liveScrollObservers = [
            NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main) { [weak self] note in
                guard let scrollView = note.object as? NSScrollView else { return }
                MainActor.assumeIsolated { self?.liveScrollStarted(scrollView) }
            },
            NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: nil, queue: .main) { [weak self] note in
                guard let scrollView = note.object as? NSScrollView else { return }
                MainActor.assumeIsolated { self?.liveScrollEnded(scrollView) }
            },
        ]
    }

    func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        liveScrollObservers.forEach(NotificationCenter.default.removeObserver)
        monitor = nil
        liveScrollObservers = []
    }

    /// A live scroll of the transcript's own scroll view (the one whose
    /// frame holds the pane's centre): the user is moving the view.
    private func liveScrollStarted(_ scrollView: NSScrollView) {
        guard !paneFrame.isEmpty, let content = scrollView.window?.contentView else { return }
        let frame = scrollView.convert(scrollView.bounds, to: content)
        let centre = CGPoint(x: paneFrame.midX, y: content.isFlipped ? paneFrame.midY : content.bounds.height - paneFrame.midY)
        guard frame.contains(centre) else { return }
        liveScrollView = scrollView
        leftBottom = true
        followLatest = false
    }

    /// The gesture is over (momentum included): ending at the bottom follows again.
    private func liveScrollEnded(_ scrollView: NSScrollView) {
        guard scrollView === liveScrollView else { return }
        liveScrollView = nil
        leftBottom = !(windowAtTail && contentMaxY - viewport < 48)
        evaluate()
    }

    private func userScrolled(_ event: NSEvent) {
        // Positive deltaY reveals earlier content (already adjusted for natural scrolling).
        guard event.scrollingDeltaY != 0, contains(event) else { return }
        if event.scrollingDeltaY > 0 {
            leftBottom = true
            followLatest = false
        } else {
            leftBottom = false
        }
    }

    private func contains(_ event: NSEvent) -> Bool {
        guard !paneFrame.isEmpty, let window = event.window, let content = window.contentView else { return true }
        let local = content.convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: content.isFlipped ? local.y : content.bounds.height - local.y)
        guard paneFrame.contains(point) else { return false }
        // Over the composer, which floats on the pane, the wheel does not
        // reach the transcript: the view there is outside its scroll view.
        var view = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        while let current = view {
            if current is NSScrollView, abs(current.frame.height - paneFrame.height) < 1, abs(current.frame.width - paneFrame.width) < 1 { return true }
            view = current.superview
        }
        return false
    }
}

// MARK: - Find

private struct FindMatch: Equatable {
    var itemId: String
    var occurrence: Int

    static func all(in items: [TranscriptItem], query: String) -> [FindMatch] {
        guard !query.isEmpty else { return [] }
        var out: [FindMatch] = []
        for item in items {
            let count = TranscriptHighlight.occurrences(of: query, in: searchableText(item))
            for occurrence in 0..<count {
                out.append(FindMatch(itemId: item.id, occurrence: occurrence))
            }
        }
        return out
    }

    static func searchableText(_ item: TranscriptItem) -> String {
        switch item {
        case .user(let turn):
            return turn.text
        case .assistant(let turn):
            return turn.text
        case .tools(let group):
            return group.calls.map { ToolMetadata.rowLabel(for: $0) + " " + $0.summary }.joined(separator: "\n")
        case .agents(let group):
            return group.agents.map { agent in
                ([agent.name, agent.objective, agent.report?.summary ?? ""] + agent.calls.map { ToolMetadata.rowLabel(for: $0) + " " + $0.summary }).joined(separator: "\n")
            }.joined(separator: "\n")
        case .approval(let approval):
            return approval.request.summary + "\n" + approval.request.details
        case .outcome(let outcome):
            return outcome.outcome.summary + "\n" + outcome.outcome.modifiedFiles.joined(separator: "\n")
        case .notice(let notice):
            return (notice.lines + notice.detailLines).joined(separator: "\n")
        }
    }
}

private struct FindBar: View {
    @Binding var query: String
    var matchCount: Int
    var cursor: Int
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onClose: () -> Void

    @FocusState private var focused: Bool
    @Environment(\.isCompactChat) private var isCompact

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(icon: Icons.search)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .accessibilityHidden(true)
                TextField("Find in chat", text: $query)
                    .textFieldStyle(.plain)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textPrimary)
                    .focused($focused)
                    .onSubmit(onNext)
                    .onExitCommand(perform: onClose)
                    .accessibilityLabel("Find in chat")
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(icon: Icons.clear)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: 320)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(focused ? Theme.accent : Theme.borderStrong, lineWidth: 1)
            )

            Text(countLabel)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: isCompact ? 0 : 64, alignment: .leading)
                .accessibilityLabel(countLabel.isEmpty ? "No search" : countLabel)

            IconButton(Icons.chevronUp, label: "Previous match", size: 12, action: onPrevious)
                .disabled(matchCount == 0)
            IconButton(Icons.chevronDown, label: "Next match", size: 12, action: onNext)
                .disabled(matchCount == 0)

            Spacer(minLength: 0)

            IconButton(Icons.close, label: "Close find", size: 12, action: onClose)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Theme.canvas)
        .hairline(.bottom)
        .onAppear {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(40))
                focused = true
            }
        }
    }

    private var countLabel: String {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "" }
        if matchCount == 0 { return "No matches" }
        return "\(cursor + 1) of \(matchCount)"
    }
}

// MARK: - Small pieces

private struct DaySeparator: View {
    var label: String

    var body: some View {
        HStack(spacing: 12) {
            line
            Text(label)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
            line
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var line: some View {
        Rectangle()
            .fill(Theme.border)
            .frame(height: 1)
            .frame(maxWidth: .infinity)
    }
}

private struct ModelMismatchNotice: View {
    var sessionModel: String
    var projectModel: String
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(icon: Icons.info)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            Text("This chat was started with \(sessionModel); new messages use \(projectModel)")
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            IconButton(Icons.close, label: "Dismiss", size: 11, action: onDismiss)
        }
        .accessibilityElement(children: .contain)
    }
}

/// Retry · Continue (blocked) · Open Settings → Model (provider_auth).
private struct ActionRow: View {
    var chat: ChatState

    @Environment(AppState.self) private var appState

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await appState.retry(chat: chat) }
            } label: {
                Label("Retry", icon: Icons.refresh)
            }
            .disabled(chat.transcript.lastUserText == nil)
            .help("Send the last message again")

            if chat.status == .finished(.blocked) {
                Button("Continue") {
                    Task { await appState.send("Continue with the unresolved items") }
                }
                .help("Ask the agent to continue with the unresolved items")
            }

            if showsModelSettings {
                Button("Open Settings → Model") {
                    appState.openSettings(.model)
                }
            }
            Spacer(minLength: 0)
        }
        .buttonStyle(.bar)
    }

    /// The endpoint is the likely cause: no key at all, an auth failure, or
    /// a probe that could not reach or use the endpoint.
    private var showsModelSettings: Bool {
        if appState.needsAPIKey { return true }
        switch chat.lastErrorKind {
        case "provider_auth"?, "provider_unsupported"?, "provider_connection"?: return true
        default: return false
        }
    }
}

private struct JumpToLatestPill: View {
    var action: () -> Void

    var body: some View {
        // Not a `Capsule`: its inner border draws stray lines at the ends.
        let shape = RoundedRectangle(cornerRadius: 15, style: .circular)
        Button(action: action) {
            HStack(spacing: 6) {
                Image(icon: Icons.arrowDown)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                Text("Jump to latest")
                    .font(.app(size: 13, weight: .medium))
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background { shape.fill(Theme.surface).floatingShadow() }
            .overlay(shape.strokeBorder(Theme.borderStrong, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Jump to latest")
    }
}

// MARK: - Composer dock

/// The composer, floating over the end of the transcript: text scrolls up to
/// the card's own edge and on behind it. The
/// "Queued · N" row is part of `ComposerView(chat:)` (V4), which renders it
/// whenever `chat.queued` is non-empty, so it is not repeated here.
private struct ComposerDock: View {
    var chat: ChatState

    @Environment(\.isCompactChat) private var isCompact

    var body: some View {
        VStack(spacing: 10) {
            if let question = chat.pendingQuestion {
                QuestionCardView(request: question, chat: chat)
                    .id(question.requestId)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            ComposerView(chat: chat)
        }
        .animation(.easeOut(duration: 0.18), value: chat.pendingQuestion?.requestId)
        .padding(.bottom, isCompact ? 14 : 16)
        .background {
            // The text goes on behind the topmost card's corners, and shows
            // neither between two cards nor under the last one.
            Theme.canvas.padding(.top, Theme.Metrics.radiusLarge)
        }
        .frame(maxWidth: Theme.Metrics.contentMaxWidth)
        .padding(.horizontal, ChatMetrics.margin(compact: isCompact))
        .frame(maxWidth: .infinity)
    }
}
