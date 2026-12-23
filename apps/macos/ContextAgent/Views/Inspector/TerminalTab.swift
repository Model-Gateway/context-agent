import SwiftUI
import AppKit

/// The Inspector Terminal tab: the selected project's `TerminalWorkspace` —
/// a horizontally scrolling strip of shell tabs ending in a "+" button, over
/// the selected shell's embedded SwiftTerm view.
struct TerminalTab: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let project = appState.selectedProject {
            TerminalPane(workspace: appState.terminals(for: project))
                .id(project.id)
        } else {
            EmptyPlaceholder(systemImage: Icons.terminal, title: "No project open", subtitle: "Open a project to get a shell in its root.")
        }
    }
}

private struct TerminalPane: View {
    var workspace: TerminalWorkspace

    var body: some View {
        VStack(spacing: 0) {
            TerminalTabStrip(workspace: workspace)
            if let session = workspace.selected {
                TerminalHost(session: session)
                    .padding(.leading, 8)
                    .padding(.top, 4)
            } else {
                EmptyPlaceholder(systemImage: Icons.terminal, title: "No terminals", subtitle: "Open a shell in the project root.", actionTitle: "New terminal") {
                    workspace.newSession()
                }
            }
        }
        .background(Theme.canvas)
        .onAppear { workspace.startIfNeeded() }
    }
}

// MARK: - Under the editor

extension AppState {
    /// The terminal icon of the editor's rail: opens the pane with the cursor
    /// in a shell, or puts it away; its shells keep running.
    func toggleEditorTerminal() {
        guard !editorTerminalVisible, let project = selectedProject else {
            editorTerminalVisible = false
            return
        }
        let workspace = terminals(for: project)
        if workspace.sessions.isEmpty { workspace.newSession() }
        editorTerminalVisible = true
        // Once the pane has taken the shell's view in.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let view = workspace.selected?.view { view.window?.makeFirstResponder(view) }
        }
    }
}

/// The terminal under the open file: the same shells as the Inspector
/// Terminal tab, under a header that names them. The last shell to exit
/// closes the pane.
struct EditorTerminalPanel: View {
    @Environment(AppState.self) private var appState
    var workspace: TerminalWorkspace

    var body: some View {
        VStack(spacing: 0) {
            header
            if let session = workspace.selected {
                TerminalHost(session: session, takesFocusOnAppear: false)
                    .padding(.leading, 14)
                    .padding(.trailing, 4)
                    .padding(.bottom, 6)
            } else {
                Color.clear
            }
        }
        .background(Theme.canvas)
        .onAppear { workspace.startIfNeeded() }
        .onChange(of: workspace.sessions.isEmpty) { _, isEmpty in
            if isEmpty { appState.editorTerminalVisible = false }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Terminal")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Terminal")
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize()
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(workspace.sessions) { session in
                        TerminalName(
                            session: session,
                            isSelected: workspace.sessions.count > 1 && session.id == workspace.selected?.id,
                            select: { workspace.selectedId = session.id },
                            close: { workspace.close(session) }
                        )
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .scrollIndicators(.never)
            HStack(spacing: 2) {
                IconButton(Icons.newChat, label: "New terminal", size: 11.5) { workspace.newSession() }
                IconButton(Icons.close, label: "Hide terminal", size: 11.5) { appState.editorTerminalVisible = false }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: 34)
    }
}

/// A shell's name in the header; a click shows it when there are several.
private struct TerminalName: View {
    var session: TerminalSession
    var isSelected: Bool
    var select: () -> Void
    var close: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: select) {
            Text(verbatim: session.displayTitle)
                .font(Theme.Font.caption)
                .foregroundStyle(isSelected || hovering ? Theme.textPrimary : Theme.textTertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .rightClickMenu {
            MenuEntry("Close terminal", icon: Icons.close, action: close)
        }
        .help(session.currentDirectory ?? session.displayTitle)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Tab strip

private struct TerminalTabStrip: View {
    var workspace: TerminalWorkspace

    private static let newButtonId = "terminal-new"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 2) {
                    ForEach(workspace.sessions) { session in
                        TerminalTabChip(
                            session: session,
                            selected: session.id == workspace.selected?.id,
                            select: { workspace.selectedId = session.id },
                            close: { withAnimation(.easeOut(duration: 0.15)) { workspace.close(session) } }
                        )
                        .id(session.id)
                        .transition(.scale(scale: 0.85).combined(with: .opacity))
                    }
                    IconButton(Icons.newChat, label: "New terminal", size: 12) {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                            workspace.newSession()
                        }
                        DispatchQueue.main.async {
                            withAnimation { proxy.scrollTo(Self.newButtonId, anchor: .trailing) }
                        }
                    }
                    .id(Self.newButtonId)
                }
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)
            }
            .scrollIndicators(.never)
            .onChange(of: workspace.selectedId) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id) }
            }
        }
        .frame(height: 36)
        .hairline(.bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Terminal tabs")
    }
}

private struct TerminalTabChip: View {
    var session: TerminalSession
    var selected: Bool
    var select: () -> Void
    var close: () -> Void

    @State private var hovering = false
    @State private var hoveringClose = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        HStack(spacing: 5) {
            Image(icon: Icons.terminal)
                .font(.system(size: 10, weight: .medium))
                .accessibilityHidden(true)
            Text(verbatim: session.displayTitle)
                .font(.app(size: 12, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 140, alignment: .leading)
            Button(action: close) {
                Image(icon: Icons.close)
                    .font(.system(size: 8, weight: .bold))
                    .frame(width: 14, height: 14)
                    .background(Circle().fill(hoveringClose ? Theme.textPrimary.opacity(0.1) : Color.clear))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || selected ? 1 : 0)
            .onHover { hoveringClose = $0 }
            .help("Close terminal")
            .accessibilityLabel("Close \(session.displayTitle)")
        }
        .foregroundStyle(selected || hovering ? Theme.textPrimary : Theme.textSecondary)
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .frame(height: 24)
        .background(shape.fill(selected ? Theme.surfaceRaised : (hovering ? Theme.surfaceRaised.opacity(0.55) : Color.clear)))
        .contentShape(shape)
        .onTapGesture(perform: select)
        .onHover { inside in
            withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
        }
        .rightClickMenu {
            MenuEntry("Close terminal", icon: Icons.close, action: close)
        }
        .help(session.currentDirectory ?? session.displayTitle)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : [.isButton])
    }
}

// MARK: - Terminal view

/// Hosts the selected session's long-lived `LocalProcessTerminalView`,
/// swapping it in when the selection changes and handing it the keyboard.
/// The Inspector's tab and the editor's pane show the same view: the one that
/// came on screen last has it.
private struct TerminalHost: NSViewRepresentable {
    var session: TerminalSession
    /// Off where the pane is on screen along with a file or a chat.
    var takesFocusOnAppear = true

    final class Coordinator {
        var sessionId: UUID?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        let previous = context.coordinator.sessionId
        // Not when the view was merely taken elsewhere: this one is on its way out.
        guard previous != session.id else { return }
        context.coordinator.sessionId = session.id
        let terminal = session.view
        container.subviews.forEach { $0.removeFromSuperview() }
        terminal.removeFromSuperview()
        terminal.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminal)
        NSLayoutConstraint.activate([
            terminal.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminal.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminal.topAnchor.constraint(equalTo: container.topAnchor),
            terminal.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        guard takesFocusOnAppear || previous != nil else { return }
        DispatchQueue.main.async {
            terminal.window?.makeFirstResponder(terminal)
        }
    }
}
