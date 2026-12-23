import SwiftUI
import AppKit

/// The centre pane under the window-wide `TopBar`: the content for
/// `appState.sidebarItem` — Welcome, Projects, the Chat tab (`ChatView` /
/// `EmptyChatView`, V2), Changes (V5) or Project (V5).
struct DetailView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.canvas)
    }

    @ViewBuilder
    private var content: some View {
        switch appState.sidebarItem {
        case .welcome:
            WelcomeView()
        case .projects:
            ProjectsView()
        case .apps:
            AppsView()
        case .chat:
            if let chat = appState.selectedChat {
                ChatView(chat: chat)
                    .id(chat.sessionId)
            } else if let project = appState.selectedProject {
                if appState.restoringSessionId != nil {
                    ChatLoadingView()
                } else {
                    EmptyChatView(project: project)
                        .id(project.id)
                }
            } else if !appState.pendingProjectPaths.isEmpty {
                // The project about to be selected is still opening: the
                // shape of the chat it will land on.
                if rememberedChatPending {
                    ChatLoadingView()
                } else {
                    EmptyChatSkeleton()
                }
            } else {
                noProject
            }
        case .changes:
            ChangesView()
        case .project:
            ProjectView()
        case .editor:
            // `MainWindow` shows `EditorModeView` instead of these panes.
            noProject
        case .account:
            ProfileView()
        }
    }

    /// The last selected project had a chat open when the app quit.
    private var rememberedChatPending: Bool {
        guard let id = appState.preferences.lastSelectedProjectId else { return false }
        return appState.preferences.lastSelectedSession[id] != nil
    }

    private var noProject: some View {
        EmptyPlaceholder(systemImage: Icons.folder, title: "No project open", subtitle: "Open a repository folder to start a chat.", actionTitle: "Open a project…") {
            Task { await appState.chooseProject() }
        }
        .background(Theme.canvas)
    }
}

// MARK: - Top bar

/// The 52 pt bar across the whole window, above every pane (ARCHITECTURE.md
/// "Top bar"): after the traffic lights the Agent | Editor switch and, in
/// Agent mode, the Chat · Changes · Project tabs; the palette search field
/// centred in the window; at the right the approvals pill, the right-pane
/// button and the Settings gear. Project, branch and the approval mode are
/// in the strip under the composer.
struct TopBar: View {
    @Environment(AppState.self) private var appState

    /// One arrangement of the bar, from roomiest to tightest.
    private struct Layout {
        /// Ideal width of the search field; nil shows the magnifier icon only.
        var paletteIdealWidth: CGFloat? = 320
        /// The Agent | Editor switch without its titles.
        var compactSwitch = false
        /// The approvals pill without the chat's title.
        var compactPill = false
    }

    /// Widest arrangement that fits: the search field narrows, then the
    /// approvals pill and the switch lose their text (only near the 960 pt
    /// minimum with an approval waiting).
    private static let layouts: [Layout] = [
        Layout(paletteIdealWidth: 320),
        Layout(paletteIdealWidth: 220),
        Layout(paletteIdealWidth: 220, compactPill: true),
        Layout(paletteIdealWidth: 140, compactPill: true),
        Layout(paletteIdealWidth: 140, compactSwitch: true, compactPill: true),
        Layout(paletteIdealWidth: nil, compactSwitch: true, compactPill: true),
    ]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Self.layouts.indices, id: \.self) { index in
                bar(Self.layouts[index])
            }
        }
        // The traffic lights sit over the bar's left edge.
        .padding(.leading, Self.trafficLightsInset)
        .padding(.trailing, 14)
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        // Empty space acts as the title bar: drag moves, double-click zooms.
        .background(TitleBarArea())
        .background(Theme.canvas)
        .hairline(.bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Top bar")
    }

    /// Room for the close / minimise / zoom buttons of the hidden title bar.
    static let trafficLightsInset: CGFloat = 92

    private func bar(_ layout: Layout) -> some View {
        CenteredBarLayout(spacing: 16, leadingInset: Self.trafficLightsInset, trailingInset: 14) {
            HStack(spacing: 10) {
                ModeSwitch(compact: layout.compactSwitch)
                if !appState.isEditorMode {
                    Theme.border
                        .frame(width: 1, height: 18)
                    TabSwitcher()
                }
            }
            .fixedSize()
            if let idealWidth = layout.paletteIdealWidth {
                paletteField
                    .frame(width: idealWidth)
            } else {
                IconButton(Icons.search, label: "Search chats and files, opens the command palette") {
                    appState.showPalette()
                }
                .help("Search chats, files and actions (⌘K)")
            }
            trailing(layout)
                .fixedSize()
        }
    }

    /// Looks like a search field; clicking it opens the command palette.
    private var paletteField: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button {
            appState.showPalette()
        } label: {
            HStack(spacing: 8) {
                Image(icon: Icons.search)
                    .font(.system(size: 11.5))
                    .accessibilityHidden(true)
                Text("Search")
                    .font(Theme.Font.secondary)
                Spacer(minLength: 8)
                Text("⌘K")
                    .font(Theme.Font.caption)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help("Search chats, files and actions (⌘K)")
        .accessibilityLabel("Search chats and files, opens the command palette")
    }

    private func trailing(_ layout: Layout) -> some View {
        let editing = appState.isEditorMode
        let paneVisible = editing ? appState.editorChatVisible : appState.inspectorVisible
        return HStack(spacing: 10) {
            if let first = appState.pendingApprovals.first {
                approvalsPill(count: appState.pendingApprovals.count, first: first, compact: layout.compactPill)
            }
            IconButton(Icons.inspector, label: editing ? (paneVisible ? "Hide chat" : "Show chat") : (paneVisible ? "Hide inspector" : "Show inspector"), isActive: paneVisible) {
                appState.toggleRightPane()
            }
            .help(editing ? "The agent chat beside your files (⇧⌘I)" : "Model, context, files, terminal, agents and browser (⇧⌘I)")
            IconButton(Icons.settings, label: "Settings", isActive: appState.sidebarItem == .account) {
                appState.openSettings()
            }
            .help("Settings (⌘,)")
        }
    }

    private func approvalsPill(count: Int, first: (chat: ChatState, request: ApprovalRequest), compact: Bool) -> some View {
        let title = count == 1 ? "1 approval waiting" : "\(count) approvals waiting"
        return Button {
            appState.select(project: first.chat.projectId, restoreSession: false)
            Task { await appState.select(session: first.chat.sessionId) }
        } label: {
            Chip(compact ? title : "\(title) · “\(ChatState.clip(first.chat.title, 28))”", systemImage: Icons.approval, style: .tinted(Theme.warning))
        }
        .buttonStyle(.plain)
        .help("\(first.request.summary) — click to open the chat")
        .accessibilityLabel("\(title) in \(first.chat.title); open the chat")
    }
}

/// Behind the top bar's controls: empty space behaves like a title bar, and
/// is the only place a drag moves the window (`isMovableByWindowBackground`
/// is off). A double-click does what System Settings → Desktop & Dock →
/// "Double-click a window's title bar to" says (zoom / fill by default, or
/// minimise, or nothing).
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                TitleBarArea.performDoubleClickAction(on: window)
            } else {
                window.performDrag(with: event)
            }
        }
    }

    static func performDoubleClickAction(on window: NSWindow) {
        let defaults = UserDefaults.standard
        let action = defaults.string(forKey: "AppleActionOnDoubleClick")
            ?? (defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") ? "Minimize" : "Maximize")
        switch action {
        case "Minimize":
            window.miniaturize(nil)
        case "None", "Do Nothing":
            break
        default:
            window.zoom(nil)
        }
    }
}

/// Three subviews: leading, centre, trailing. The centre one is centred in
/// the window (the bar is inset by `leadingInset` / `trailingInset` from the
/// window edges) and slides sideways only as far as needed to keep
/// `spacing` from its neighbours. Its ideal width is the three ideal widths
/// plus spacing, which is what `ViewThatFits` compares.
struct CenteredBarLayout: Layout {
    var spacing: CGFloat
    var leadingInset: CGFloat
    var trailingInset: CGFloat

    init(spacing: CGFloat, leadingInset: CGFloat, trailingInset: CGFloat) {
        self.spacing = spacing
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ideal = sizes.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(subviews.count - 1, 0))
        let height = sizes.map(\.height).max() ?? 0
        return CGSize(width: proposal.width ?? ideal, height: proposal.height ?? height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(sizes[0]))
        subviews[2].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(sizes[2]))
        let windowCenter = bounds.midX + (trailingInset - leadingInset) / 2
        let lowest = bounds.minX + sizes[0].width + spacing
        let highest = bounds.maxX - sizes[2].width - spacing - sizes[1].width
        let x = max(lowest, min(windowCenter - sizes[1].width / 2, highest))
        subviews[1].place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(sizes[1]))
    }
}

// MARK: - Tabs

/// Agent | Editor: a grey track with the current mode's card on it. The
/// editor needs a project; its half shows a dot while files have unsaved
/// edits and it is not on show.
private struct ModeSwitch: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection
    var compact = false

    var body: some View {
        let editing = appState.isEditorMode
        HStack(spacing: 0) {
            segment("Agent", icon: Icons.chat, selected: !editing, help: "Chat with the agent (⌘1)") { appState.setEditorMode(false) }
            segment("Editor", icon: Icons.editor, selected: editing, dot: !editing && unsaved > 0, help: unsaved > 0 ? "Edit files beside the chat (⌘4) · \(unsaved) unsaved" : "Edit files beside the chat (⌘4)") { appState.setEditorMode(true) }
                .disabled(appState.selectedProject == nil)
                .opacity(appState.selectedProject == nil ? 0.5 : 1)
        }
        .padding(2)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86), value: editing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
    }

    private var unsaved: Int {
        appState.selectedProject.flatMap { appState.editors[$0.id]?.unsavedCount } ?? 0
    }

    private func segment(_ title: String, icon: String, selected: Bool, dot: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button(action: action) {
            HStack(spacing: 6) {
                Image(icon: icon)
                    .font(.system(size: 11.5))
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                if !compact {
                    Text(title)
                        .font(.app(size: 13, weight: .medium))
                }
            }
            .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
            .padding(.leading, 9)
            .padding(.trailing, compact ? 9 : 10)
            .frame(height: 26)
            .background {
                if selected {
                    shape
                        .fill(Theme.surface)
                        .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
                        .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "mode", in: selection)
                }
            }
            .overlay(alignment: .topTrailing) {
                if dot {
                    Circle()
                        .fill(Theme.warning)
                        .frame(width: 6, height: 6)
                        .padding(4)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Chat · Changes · Project, the screens of Agent mode; the one on show has
/// a grey fill. Disabled without a project.
private struct TabSwitcher: View {
    @Environment(AppState.self) private var appState

    private struct Tab: Identifiable {
        let item: SidebarItem
        let title: String
        let shortcut: String
        var id: String { item.rawValue }
    }

    private static let tabs: [Tab] = [
        Tab(item: .chat, title: "Chat", shortcut: "⌘1"),
        Tab(item: .changes, title: "Changes", shortcut: "⌘2"),
        Tab(item: .project, title: "Project", shortcut: "⌘3"),
    ]

    var body: some View {
        let project = appState.selectedProject
        HStack(spacing: 2) {
            ForEach(Self.tabs) { tab in
                TabPill(title: tab.title, isSelected: project != nil && appState.sidebarItem == tab.item, count: tab.item == .changes ? project?.dirtyCount ?? 0 : 0) {
                    appState.sidebarItem = tab.item
                    if tab.item == .chat { appState.composerFocusToken += 1 }
                }
                .help("\(tab.title) (\(tab.shortcut))")
            }
        }
        .disabled(project == nil)
        .opacity(project == nil ? 0.5 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }
}

private struct TabPill: View {
    var title: String
    var isSelected: Bool
    /// Changed files, after the title.
    var count: Int
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.app(size: 13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected || hovering ? Theme.textPrimary : Theme.textSecondary)
                if count > 0 {
                    Text("\(count)")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(isSelected ? Theme.surfaceRaised : Color.clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
        }
        .accessibilityLabel(count > 0 ? "\(title), \(count)" : title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Previews

#Preview("Detail · welcome") {
    DetailView()
        .frame(width: 900, height: 700)
        .environment(MainWindowPreview.appState())
}

#Preview("Detail · changes") {
    let state = MainWindowPreview.appState()
    state.sidebarItem = .changes
    return DetailView()
        .frame(width: 900, height: 700)
        .environment(state)
}
