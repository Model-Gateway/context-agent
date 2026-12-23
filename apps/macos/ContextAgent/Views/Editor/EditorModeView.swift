import SwiftUI
import AppKit

/// Everything under the top bar while the window is in Editor mode
/// (`AppState.isEditorMode`): icon rail · files, search or changes · the open
/// files over the terminal · the chat, with a status bar along the bottom.
struct EditorModeView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let project = appState.selectedProject {
            VStack(spacing: 0) {
                GeometryReader { geometry in
                    EditorPanes(project: project, available: geometry.size)
                }
                EditorStatusBar(project: project, workspace: appState.editor(for: project))
            }
            .id(project.id)
            .background(Theme.canvas)
            .onAppear {
                if appState.editor(for: project).selected != nil { AppState.focusCode() }
            }
        }
    }
}

// MARK: - Panes

/// The panes side by side. It reads their sizes and which are open, nothing
/// of the file being edited, so typing redraws none of them.
private struct EditorPanes: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let project: ProjectState
    let available: CGSize

    /// Defaults, and how far each pane narrows before its neighbours give way.
    enum Metrics {
        static let rail: CGFloat = 44
        static let panel: CGFloat = 228, panelMin: CGFloat = 180, panelMax: CGFloat = 480
        static let chat: CGFloat = 368, chatMin: CGFloat = 320, chatMax: CGFloat = 720
        static let terminal: CGFloat = 176, terminalMin: CGFloat = 100
        static let centreMin: CGFloat = 360, codeMin: CGFloat = 160
    }

    /// Room for the side panes once the centre has its minimum. Even at the
    /// smallest window (960 pt) both fit at their own minimum.
    private var room: CGFloat { available.width - Metrics.rail - Metrics.centreMin }

    /// The remembered widths, narrowed to the window: the chat gives way
    /// first, then the left pane. They grow back with the window.
    private var widths: (panel: CGFloat, chat: CGFloat) {
        var panel = appState.editorPanel == nil ? 0 : max(CGFloat(appState.preferences.editorPanelWidth), Metrics.panelMin)
        var chat = appState.editorChatVisible ? max(CGFloat(appState.preferences.editorChatWidth), Metrics.chatMin) : 0
        var excess = panel + chat - room
        if excess > 0, chat > 0 {
            let cut = min(excess, chat - Metrics.chatMin)
            chat -= cut
            excess -= cut
        }
        if excess > 0, panel > 0 { panel -= min(excess, panel - Metrics.panelMin) }
        return (panel, chat)
    }

    var body: some View {
        let widths = widths
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.2)
        HStack(spacing: 0) {
            ActivityRail(project: project)
                .zIndex(2)
            if let panel = appState.editorPanel {
                sidePane(panel)
                    .frame(width: widths.panel)
                    .hairline(.trailing)
                    .overlay(alignment: .trailing) {
                        ResizeHandle(edge: .trailing, size: widths.panel, range: panelRange, defaultSize: Metrics.panel) {
                            appState.preferences.editorPanelWidth = Double($0)
                        }
                    }
                    .zIndex(1)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
            }
            centre
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .layoutPriority(1)
            if appState.editorChatVisible {
                EditorChatPane(project: project)
                    .frame(width: widths.chat)
                    .hairline(.leading)
                    .overlay(alignment: .leading) {
                        ResizeHandle(edge: .leading, size: widths.chat, range: chatRange(panel: widths.panel), defaultSize: Metrics.chat) {
                            appState.preferences.editorChatWidth = Double($0)
                        }
                    }
                    .zIndex(1)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            }
        }
        .animation(animation, value: appState.editorPanel == nil)
        .animation(animation, value: appState.editorChatVisible)
        .animation(animation, value: appState.editorTerminalVisible)
    }

    private var panelRange: ClosedRange<CGFloat> {
        let most = room - (appState.editorChatVisible ? Metrics.chatMin : 0)
        return Metrics.panelMin...max(Metrics.panelMin, min(Metrics.panelMax, most))
    }

    private func chatRange(panel: CGFloat) -> ClosedRange<CGFloat> {
        Metrics.chatMin...max(Metrics.chatMin, min(Metrics.chatMax, room - panel))
    }

    private func sidePane(_ panel: EditorPanel) -> some View {
        Group {
            switch panel {
            case .files: FilesTab()
            case .search: SearchPane(project: project, search: appState.editor(for: project).search)
            case .changes: ChangesSidePane(project: project)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.canvas)
        .clipped()
    }

    private var centre: some View {
        let most = max(Metrics.terminalMin, available.height - Metrics.codeMin)
        let height = min(max(CGFloat(appState.preferences.editorTerminalHeight), Metrics.terminalMin), most)
        return VStack(spacing: 0) {
            EditorView()
            if appState.editorTerminalVisible {
                EditorTerminalPanel(workspace: appState.terminals(for: project))
                    .frame(height: height)
                    .hairline(.top)
                    .overlay(alignment: .top) {
                        ResizeHandle(edge: .top, size: height, range: Metrics.terminalMin...most, defaultSize: Metrics.terminal) {
                            appState.preferences.editorTerminalHeight = Double($0)
                        }
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
            }
        }
    }
}

// MARK: - Icon rail

/// Files, search and changes at the top, the terminal at the bottom. The
/// icon of the open pane closes it.
private struct ActivityRail: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState

    var body: some View {
        VStack(spacing: 4) {
            item(.files, icon: "files", label: "Files")
            item(.search, icon: Icons.search, label: "Search", help: "Search in files (⌘⇧F)")
            item(.changes, icon: Icons.changes, label: "Changes", badge: project.dirtyCount)
            Spacer(minLength: 0)
            RailButton(icon: Icons.terminal, label: appState.editorTerminalVisible ? "Hide terminal" : "Show terminal", isOpen: appState.editorTerminalVisible) {
                appState.toggleEditorTerminal()
            }
        }
        .padding(.vertical, 8)
        .frame(width: EditorPanes.Metrics.rail)
        .frame(maxHeight: .infinity)
        .background(Theme.surfaceSunken)
        .hairline(.trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editor panes")
    }

    private func item(_ panel: EditorPanel, icon: String, label: String, help: String? = nil, badge: Int = 0) -> some View {
        let isOpen = appState.editorPanel == panel
        return RailButton(icon: icon, label: label, help: help, isOpen: isOpen, isHighlighted: isOpen, badge: badge) {
            appState.editorPanel = isOpen ? nil : panel
        }
    }
}

private struct RailButton: View {
    let icon: String
    let label: String
    var help: String?
    var isOpen = false
    var isHighlighted = false
    var badge = 0
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(icon: icon)
                .font(.system(size: 14))
                .foregroundStyle(isHighlighted || hovering ? Theme.textPrimary : Theme.textTertiary)
                .frame(width: 32, height: 32)
                .background(isHighlighted ? Theme.border : hovering ? Theme.surfaceRaised : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(verbatim: badge > 99 ? "99+" : "\(badge)")
                            .font(.app(size: 9, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(Theme.accent, in: Capsule())
                            .offset(y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help ?? label)
        .accessibilityLabel(badge > 0 ? "\(label), \(badge)" : label)
        .accessibilityAddTraits(isOpen ? [.isSelected] : [])
    }
}

// MARK: - Chat

/// The agent beside the code: the chat's title, which lists the project's
/// recent chats, a button for a new one, and the same chat as in Agent mode.
private struct EditorChatPane: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState

    var body: some View {
        VStack(spacing: 0) {
            header
            // Over a clear view: whatever the chat's own minimum, it never
            // makes the pane wider than it was dragged and covers the code.
            Color.clear
                .overlay { content.environment(\.isCompactChat, true) }
                .clipped()
        }
        .background(Theme.canvas)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chat")
    }

    @ViewBuilder
    private var content: some View {
        if let chat = appState.selectedChat {
            ChatView(chat: chat)
                .id(chat.sessionId)
        } else if appState.restoringSessionId != nil {
            ChatLoadingView()
        } else {
            EmptyChatView(project: project)
        }
    }

    private var title: String { appState.selectedChat?.title ?? "New chat" }

    private var header: some View {
        HStack(spacing: 6) {
            MenuButton(width: 300) {
                recentChats
            } label: {
                HStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(.app(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(icon: Icons.chevronDown)
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .help("Recent chats")
            .accessibilityLabel("Chat: \(title)")
            Spacer(minLength: 4)
            IconButton(Icons.newChat, label: "New chat", size: 12.5) {
                appState.newChat()
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 7)
        .frame(height: 38)
        .hairline(.bottom)
    }

    @MenuBuilder
    private var recentChats: [MenuEntry] {
        let chats = project.sessions.sorted { $0.updatedDate > $1.updatedDate }.prefix(12)
        if !chats.isEmpty { MenuEntry.heading("Recent chats") }
        for chat in chats {
            MenuEntry(ChatState.clip(chat.title, 40), icon: Icons.chat, hint: TranscriptFormat.relative(chat.updatedDate), isChecked: chat.id == appState.selectedSessionId) {
                Task { await appState.select(session: chat.id) }
            }
        }
        MenuEntry.divider
        MenuEntry("Search chats…", icon: Icons.search, hint: "⌘K") { appState.showPalette() }
        MenuEntry("Show in Agent mode", icon: Icons.openFull) { appState.sidebarItem = .chat }
    }
}

// MARK: - Status bar

/// Along the bottom of the window: the branch and what the language server or
/// the index says about the code at the cursor; at the right the save state,
/// the position, the indentation and the language.
private struct EditorStatusBar: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let workspace: EditorWorkspace

    var body: some View {
        HStack(spacing: 14) {
            if let branch = project.branch, !branch.isEmpty {
                Button {
                    appState.editorPanel = .changes
                } label: {
                    HStack(spacing: 5) {
                        Image(icon: Icons.branch)
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                        Text(verbatim: branch)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 220, alignment: .leading)
                            .fixedSize()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("On \(branch). Show the changes")
                .accessibilityLabel("Branch \(branch)")
            }
            if let document = workspace.selected, document.kind == .text, !document.loading, document.loadError == nil {
                DocumentStatus(project: project, document: document)
            } else {
                Spacer(minLength: 0)
            }
        }
        .font(Theme.Font.caption)
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(Theme.surfaceSunken)
        .hairline(.top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editor status")
    }
}

/// The part that follows the cursor.
private struct DocumentStatus: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let document: EditorDocument

    var body: some View {
        if document.errorCount > 0 || document.warningCount > 0 { problems }
        symbol
            .layoutPriority(-1)
        Spacer(minLength: 0)
        if document.saving {
            Text("Saving…")
                .foregroundStyle(Theme.textTertiary)
        } else if document.isDirty, !document.truncated {
            Button("Unsaved") { Task { await appState.save(document, in: project) } }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize()
                .help("Save (⌘S)")
                .accessibilityLabel("Unsaved, save \(document.name)")
        }
        Text(verbatim: "Ln \(document.cursorLine), Col \(document.cursorColumn)")
            .monospacedDigit()
            .fixedSize()
        Text(verbatim: document.indentation)
            .fixedSize()
        Text(verbatim: language)
            .fixedSize()
            .help(document.lspServer.map { "Completion, hover and problems from \(($0 as NSString).lastPathComponent)" } ?? "Completion from the project’s index")
    }

    private var problems: some View {
        HStack(spacing: 8) {
            if document.errorCount > 0 { count(document.errorCount, icon: Icons.failed, tint: Theme.danger) }
            if document.warningCount > 0 { count(document.warningCount, icon: Icons.warning, tint: Theme.warning) }
        }
        .fixedSize()
        .help(problemsSummary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(problemsSummary)
    }

    private func count(_ count: Int, icon: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(icon: icon)
                .font(.system(size: 10))
                .foregroundStyle(tint)
            Text(verbatim: "\(count)")
        }
    }

    /// The server's hover, else the index's definition, which a click opens.
    @ViewBuilder
    private var symbol: some View {
        if let hover = document.cursorHover {
            Text(verbatim: hover)
                .font(.code(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(hover)
        } else if let symbol = document.cursorSymbol {
            Button {
                appState.openInEditor(path: symbol.path, line: symbol.line, in: project)
            } label: {
                Text(verbatim: symbol.signature ?? "\(symbol.kind) \(symbol.name)")
                    .font(.code(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .help("\(symbol.path):\(symbol.line)\nGo to the definition of \(symbol.name) (also ⌘-click it)")
            .accessibilityLabel("Go to the definition of \(symbol.name)")
        }
    }

    private var language: String {
        guard let name = document.languageName, !name.isEmpty else { return document.language.displayName }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    private var problemsSummary: String {
        var parts: [String] = []
        if document.errorCount > 0 { parts.append("\(document.errorCount) error\(document.errorCount == 1 ? "" : "s")") }
        if document.warningCount > 0 { parts.append("\(document.warningCount) warning\(document.warningCount == 1 ? "" : "s")") }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Previews

#Preview("Editor mode") {
    let state = MainWindowPreview.appState()
    state.sidebarItem = .editor
    return EditorModeView()
        .frame(width: 1440, height: 848)
        .environment(state)
}
