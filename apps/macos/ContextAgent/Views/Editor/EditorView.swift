import SwiftUI
import AppKit

/// The centre of the editor (⌘4, `EditorModeView`): the selected project's
/// open documents as a tab strip over the selected one's path and
/// `CodeEditor`. Files arrive from the left pane and the "Open in Editor"
/// items of every file menu; images and PDFs get viewers instead of the text
/// view.
struct EditorView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let project = appState.selectedProject {
            EditorPane(project: project, workspace: appState.editor(for: project))
                .id(project.id)
        } else {
            EmptyPlaceholder(systemImage: Icons.folder, title: "No project open", subtitle: "Open a project to edit its files.")
                .background(Theme.canvas)
        }
    }
}

private struct EditorPane: View {
    @Environment(AppState.self) private var appState
    var project: ProjectState
    var workspace: EditorWorkspace

    var body: some View {
        VStack(spacing: 0) {
            if workspace.documents.isEmpty {
                EmptyPlaceholder(
                    systemImage: Icons.editor,
                    title: "No file open",
                    subtitle: appState.editorPanel == .files ? "Pick a file on the left, or press ⌘⇧F to search in all of them." : "Pick one of the project’s files, or press ⌘⇧F to search in all of them.",
                    actionTitle: appState.editorPanel == .files ? nil : "Show files",
                    action: { appState.showFilesTab() }
                )
            } else {
                EditorTabStrip(project: project, workspace: workspace)
                if let document = workspace.selected {
                    DocumentPane(project: project, document: document)
                        .id(document.path)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
        // The agent (or a checkout) changed files: clean documents follow the disk.
        .onChange(of: project.gitStatus) { appState.refreshCleanDocuments(in: project) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editor")
    }
}

// MARK: - Tab strip

private struct EditorTabStrip: View {
    @Environment(AppState.self) private var appState
    var project: ProjectState
    var workspace: EditorWorkspace

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(workspace.documents) { document in
                        let others = workspace.documents.filter { $0.path != document.path }
                        let toTheRight = Array(workspace.documents.drop { $0.path != document.path }.dropFirst())
                        EditorTabChip(
                            document: document,
                            selected: document.path == workspace.selectedPath,
                            select: { workspace.selectedPath = document.path },
                            close: { appState.closeDocument(document, in: project) },
                            closeOthers: others.isEmpty ? nil : { appState.closeDocuments(others, selecting: document, in: project) },
                            closeToTheRight: toTheRight.isEmpty ? nil : { appState.closeDocuments(toTheRight, selecting: document, in: project) }
                        )
                        .id(document.path)
                    }
                }
            }
            .scrollIndicators(.never)
            .onChange(of: workspace.selectedPath) { _, path in
                if let path { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(path) } }
            }
        }
        .frame(height: 38)
        .background(Theme.surfaceSunken)
        .hairline(.bottom)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open files")
    }
}

/// File name with a close button, a dot in its place while unsaved (until
/// the pointer is over the tab); the context menu closes it, the others or
/// the tabs to its right.
private struct EditorTabChip: View {
    var document: EditorDocument
    var selected: Bool
    var select: () -> Void
    var close: () -> Void
    /// `nil` when there is nothing to close (the item is then disabled).
    var closeOthers: (() -> Void)?
    var closeToTheRight: (() -> Void)?

    @State private var hovering = false
    @State private var hoveringClose = false

    var body: some View {
        HStack(spacing: 7) {
            Image(icon: Icons.fileType(document.path))
                .font(.system(size: 11.5))
                .foregroundStyle(selected ? Theme.textSecondary : Theme.textTertiary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(verbatim: document.name)
                .font(.app(size: 13, weight: selected ? .medium : .regular))
                .foregroundStyle(selected || hovering ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .fixedSize()
            if document.isDirty, !hovering {
                Circle()
                    .fill(Theme.textSecondary)
                    .frame(width: 7, height: 7)
                    .frame(width: 12, height: 12)
                    .help("Unsaved changes")
            } else {
                Button(action: close) {
                    Image(icon: Icons.close)
                        .font(.system(size: 10))
                        .foregroundStyle(hoveringClose ? Theme.textPrimary : Theme.textTertiary)
                        .frame(width: 18, height: 18)
                        .background(hoveringClose ? Theme.border : Color.clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveringClose = $0 }
                .padding(-3)
                .help(document.isDirty ? "Close (unsaved changes)" : "Close")
                .accessibilityLabel("Close \(document.name)")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: 38)
        .background(selected ? Theme.canvas : Color.clear)
        .hairline(.trailing)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .rightClickMenu {
            MenuEntry("Close", icon: Icons.close, action: close)
            MenuEntry("Close others", icon: Icons.close) { closeOthers?() }
                .disabled(closeOthers == nil)
            MenuEntry("Close tabs to the right", icon: Icons.close) { closeToTheRight?() }
                .disabled(closeToTheRight == nil)
        }
        .help(document.path)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(document.name)\(document.isDirty ? ", unsaved" : "")")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - Breadcrumb

/// Folders › file › class › function around the cursor.
private struct Breadcrumb: View {
    var document: EditorDocument

    /// What the index knows the cursor is in, kept until it leaves its lines
    /// (`cursorSymbol` is only there while the cursor is on a name).
    @State private var scope: SymbolInfo?

    var body: some View {
        HStack(spacing: 5) {
            let path = document.path.split(separator: "/").map(String.init)
            ForEach(Array(path.enumerated()), id: \.offset) { index, name in
                if index > 0 { chevron }
                part(name, tint: Theme.textTertiary)
                    .layoutPriority(index == path.count - 1 ? 1 : 0)
            }
            if let scope {
                if let parent = scope.parent, !parent.isEmpty {
                    chevron
                    part(parent, tint: Theme.textSecondary)
                }
                chevron
                part(scope.name, tint: Theme.textSecondary)
                    .layoutPriority(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .help(document.path)
        .onChange(of: document.cursorSymbol, initial: true) { _, symbol in
            if let symbol, symbol.path == document.path, contains(symbol) { scope = symbol }
        }
        .onChange(of: document.cursorLine) {
            if let scope, !contains(scope) { self.scope = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([document.path, scope?.parent, scope?.name] as [String?]).compactMap { $0 }.joined(separator: ", "))
    }

    private func contains(_ symbol: SymbolInfo) -> Bool {
        symbol.line <= document.cursorLine && document.cursorLine <= symbol.endLine
    }

    private var chevron: some View {
        Image(icon: Icons.chevronRight)
            .font(.system(size: 9))
            .foregroundStyle(Theme.textTertiary)
            .frame(width: 11)
    }

    private func part(_ text: String, tint: Color) -> some View {
        Text(verbatim: text)
            .font(Theme.Font.caption)
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

// MARK: - Document

private struct DocumentPane: View {
    @Environment(AppState.self) private var appState
    var project: ProjectState
    var document: EditorDocument

    var body: some View {
        VStack(spacing: 0) {
            Breadcrumb(document: document)
            switch document.kind {
            case .image where project.isRemote, .pdf where project.isRemote:
                // The file is on the host; only text comes over `file/read`.
                EmptyPlaceholder(systemImage: Icons.remoteProject, title: "Not available for remote projects", subtitle: "Images and PDFs of a project on a remote host are not fetched. Open the file on \(project.host?.displayName ?? "the host").")
            case .image:
                ImageDocumentView(url: appState.fileURL(of: document, in: project))
            case .pdf:
                PDFDocumentView(url: appState.fileURL(of: document, in: project))
            case .binary:
                BinaryDocumentView(project: project, document: document)
            case .text:
                textContent
            }
        }
    }

    @ViewBuilder
    private var textContent: some View {
        Group {
            if let error = document.loadError {
                EmptyPlaceholder(systemImage: Icons.warning, title: "Could not open \(document.name)", subtitle: error, actionTitle: "Try again") {
                    Task { await appState.load(document, in: project) }
                }
            } else if document.loading {
                VStack(spacing: 10) {
                    BrailleSpinner(size: 14, tint: Theme.textTertiary)
                    Text("Opening \(document.name)…")
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                banners
                CodeEditor(project: project, document: document)
                    // Looked up again where the cursor lands.
                    .onAppear { (document.cursorSymbol, document.cursorHover) = (nil, nil) }
            }
        }
    }

    @ViewBuilder
    private var banners: some View {
        if document.conflict {
            EditorBanner(systemImage: Icons.warning, tint: Theme.warning, text: "\(document.name) changed on disk since you opened it. Reload it (your edits are lost) or overwrite it.") {
                Button("Reload") { Task { await appState.load(document, in: project) } }
                Button("Overwrite") { Task { await appState.save(document, in: project, overwrite: true) } }
            }
        }
        if document.truncated {
            EditorBanner(systemImage: Icons.info, tint: Theme.textSecondary, text: "Only the first \(ByteCountFormatter.string(fromByteCount: Int64(document.text.utf8.count), countStyle: .file)) of the file are shown; it is read-only here.") {
                Button("Open in default app") { appState.reveal(path: document.path, in: project, action: .openWithEditor) }
            }
        }
    }
}

private struct EditorBanner<Actions: View>: View {
    var systemImage: String
    var tint: Color
    var text: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(icon: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
                .buttonStyle(.bar)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(tint.opacity(0.08))
        .hairline(.bottom)
    }
}

// MARK: - Previews

#Preview("Editor · empty") {
    let state = MainWindowPreview.appState()
    state.sidebarItem = .editor
    return EditorView()
        .frame(width: 900, height: 700)
        .environment(state)
}
