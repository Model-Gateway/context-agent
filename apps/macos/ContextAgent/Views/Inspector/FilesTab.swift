import SwiftUI
import AppKit

/// The selected project's tree, in the editor's left pane and the Inspector
/// Files tab: read from disk one folder at a time as it is expanded (through `fs/list` on the project's
/// connection for a project on a remote host). Changed files carry their
/// git status letter and folders holding changes a dot; a click opens a
/// file in the editor, whose open file stays selected; the context menu has the usual path actions
/// (including Open with Default Editor; Finder actions only locally) and
/// the file operations: New File · New Folder · Rename · Duplicate ·
/// Move to Trash (Delete on a remote host), through `file/create`,
/// `file/move`, `file/copy` and `file/delete`. Names are typed in the tree
/// itself (`FileTreeModel.editing`).
struct FilesTab: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let project = appState.selectedProject {
            FileTreePane(project: project, tree: project.fileTree)
                .id(project.id)
        } else {
            EmptyPlaceholder(systemImage: Icons.folder, title: "No project open", subtitle: "Open a project to browse its files.")
        }
    }
}

// MARK: - Model

struct FileNode: Identifiable, Equatable {
    /// Path relative to the project root.
    var path: String
    var name: String
    var isDirectory: Bool
    var id: String { path }
}

/// Lazily loaded directory listings of one project root: `FileManager`
/// for a local project, `fs/list` on `remote` for one on a host.
@MainActor
@Observable
final class FileTreeModel {
    let root: String
    /// The host's connection, nil for a local project.
    let remote: BackendClient?
    /// Relative directory path ("" for the root) → its sorted entries.
    private(set) var children: [String: [FileNode]] = [:]
    var expanded: Set<String> = []
    var selectedPath: String?
    /// Folders whose remote listing is in flight.
    private(set) var loading: Set<String> = []

    /// Counts remote reloads, so only the newest one lands.
    @ObservationIgnored private var reloadGeneration = 0

    /// A name being typed in the tree.
    enum Edit: Equatable {
        /// The row at `path` shows a field holding its name.
        case rename(path: String)
        /// A blank row at the top of `parent` ("" for the root).
        case create(parent: String, isDirectory: Bool)
    }
    var editing: Edit?

    /// Name of the blank row's node while a new entry is being named (no
    /// real file can be called this).
    static let draftName = "\u{0}"

    /// Never listed: git internals and Finder metadata.
    private static let hiddenNames: Set<String> = [".git", ".DS_Store"]

    init(root: String, remote: BackendClient? = nil) {
        self.root = root
        self.remote = remote
    }

    var isRemote: Bool { remote != nil }

    func toggle(_ node: FileNode) {
        guard node.isDirectory else { return }
        if expanded.contains(node.path) {
            expanded.remove(node.path)
        } else {
            if children[node.path] == nil { load(node.path) }
            expanded.insert(node.path)
        }
    }

    func collapseAll() {
        expanded.removeAll()
        if case .create(let parent, _) = editing, !parent.isEmpty { editing = nil }
    }

    /// The listed node at `path`, if its folder has been read.
    func node(at path: String) -> FileNode? {
        children[Self.parent(of: path)]?.first { $0.path == path }
    }

    /// Where a new entry goes when none was pointed at: the selected folder,
    /// the folder of the selected file, else the root.
    var creationTarget: String {
        guard let selectedPath, let node = node(at: selectedPath) else { return "" }
        return node.isDirectory ? node.path : Self.parent(of: node.path)
    }

    /// Opens `parent` and shows a blank row in it to type the new name into.
    func beginCreate(in parent: String, isDirectory: Bool) {
        expandThrough(parent)
        editing = .create(parent: parent, isDirectory: isDirectory)
    }

    func beginRename(_ node: FileNode) {
        selectedPath = node.path
        editing = .rename(path: node.path)
    }

    /// Selects the file the editor shows, opening the folders above it.
    func follow(_ path: String) {
        guard path != selectedPath else { return }
        expandThrough(Self.parent(of: path))
        selectedPath = path
    }

    /// After a create or a copy: re-reads the tree, opens the folders above
    /// `path` and selects it.
    func reveal(_ path: String) {
        expandThrough(Self.parent(of: path))
        reload()
        selectedPath = path
    }

    /// After a rename or a move: what was expanded, listed and selected
    /// under `old` stays so under `new`.
    func entryMoved(from old: String, to new: String) {
        func remap(_ path: String) -> String {
            if path == old { return new }
            return path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
        }
        expanded = Set(expanded.map(remap))
        children = Dictionary(children.map { (remap($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        selectedPath = selectedPath.map(remap)
        expandThrough(Self.parent(of: new))
        reload()
    }

    /// Expands `folder` and every folder above it.
    private func expandThrough(_ folder: String) {
        var path = folder
        while !path.isEmpty {
            if children[path] == nil { load(path) }
            expanded.insert(path)
            path = Self.parent(of: path)
        }
    }

    /// Re-reads the root and every folder listed so far (after git status
    /// changes or the refresh button); folders that vanished are dropped.
    func reload() {
        if let remote {
            reloadRemote(through: remote)
            return
        }
        let listed = Set(children.keys).union([""])
        children.removeAll()
        for path in listed.sorted() where path.isEmpty || children[Self.parent(of: path)]?.contains(where: { $0.path == path }) == true {
            load(path)
        }
        expanded = expanded.filter { children[$0] != nil }
    }

    func loadRootIfNeeded() {
        if children[""] == nil { load("") }
    }

    /// Rows in display order: each folder's entries follow it while expanded.
    var visibleRows: [(node: FileNode, depth: Int)] {
        var rows: [(node: FileNode, depth: Int)] = []
        func walk(_ path: String, depth: Int) {
            if case .create(let parent, let isDirectory) = editing, parent == path {
                rows.append((FileNode(path: path.isEmpty ? Self.draftName : path + "/" + Self.draftName, name: "", isDirectory: isDirectory), depth))
            }
            for node in children[path] ?? [] {
                rows.append((node, depth))
                if node.isDirectory, expanded.contains(node.path) {
                    walk(node.path, depth: depth + 1)
                }
            }
        }
        walk("", depth: 0)
        return rows
    }

    private func load(_ path: String) {
        if let remote {
            loadRemote(path, through: remote)
            return
        }
        let url = path.isEmpty ? URL(fileURLWithPath: root) : URL(fileURLWithPath: root).appendingPathComponent(path)
        let keys: [URLResourceKey] = [.isDirectoryKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else {
            children[path] = []
            return
        }
        children[path] = entries.compactMap { entry -> FileNode? in
            let name = entry.lastPathComponent
            guard !Self.hiddenNames.contains(name) else { return nil }
            let isDirectory = (try? entry.resourceValues(forKeys: Set(keys)))?.isDirectory ?? false
            return FileNode(path: path.isEmpty ? name : path + "/" + name, name: name, isDirectory: isDirectory)
        }
        .sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// The remote `reload`: the listings are fetched level by level and
    /// replace the tree in one step when all have answered, so the rows
    /// neither blank nor collapse meanwhile. A newer reload supersedes it.
    private func reloadRemote(through client: BackendClient) {
        reloadGeneration += 1
        let generation = reloadGeneration
        let listed = Set(children.keys).union(expanded).union([""]).sorted()
        let root = root
        Task { [weak self] in
            var fresh: [String: [FileNode]] = [:]
            for path in listed {
                // Parents sort before their children: a folder that vanished is skipped with everything in it.
                if !path.isEmpty, fresh[Self.parent(of: path)]?.contains(where: { $0.path == path && $0.isDirectory }) != true { continue }
                guard let listing = try? await client.fsList(path: path.isEmpty ? root : root + "/" + path) else { continue }
                fresh[path] = listing.entries
                    .filter { !Self.hiddenNames.contains($0.name) }
                    .map { FileNode(path: path.isEmpty ? $0.name : path + "/" + $0.name, name: $0.name, isDirectory: $0.isDir) }
            }
            guard let self, generation == self.reloadGeneration, fresh[""] != nil else { return }
            self.children = fresh
            self.expanded = self.expanded.filter { fresh[$0] != nil }
        }
    }

    /// `fs/list` of the folder on the host; the rows appear when it answers
    /// (an empty list meanwhile, so the chevron shows at once).
    private func loadRemote(_ path: String, through client: BackendClient) {
        guard !loading.contains(path) else { return }
        loading.insert(path)
        if children[path] == nil { children[path] = [] }
        let absolute = path.isEmpty ? root : root + "/" + path
        Task { [weak self] in
            let listing = try? await client.fsList(path: absolute)
            guard let self else { return }
            self.loading.remove(path)
            guard let listing else { return }
            self.children[path] = listing.entries
                .filter { !Self.hiddenNames.contains($0.name) }
                .map { FileNode(path: path.isEmpty ? $0.name : path + "/" + $0.name, name: $0.name, isDirectory: $0.isDir) }
        }
    }

    static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }
}

// MARK: - Pane

private struct FileTreePane: View {
    @Environment(AppState.self) private var appState
    var project: ProjectState
    var tree: FileTreeModel

    /// Changed path → status letter, and every folder above a changed path.
    private var changes: (files: [String: String], folders: Set<String>) {
        var files: [String: String] = [:]
        var folders: Set<String> = []
        for file in project.gitStatus?.files ?? [] {
            let path = file.path.hasSuffix("/") ? String(file.path.dropLast()) : file.path
            files[path] = file.code
            var parent = path
            while let slash = parent.lastIndex(of: "/") {
                parent = String(parent[..<slash])
                folders.insert(parent)
            }
        }
        return (files, folders)
    }

    /// The file the editor shows.
    private var openPath: String? { appState.editor(for: project).selectedPath }

    var body: some View {
        let changes = changes
        VStack(spacing: 0) {
            FileTreeHeader(project: project, tree: tree)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tree.visibleRows, id: \.node.id) { row in
                            if row.node.name.isEmpty || tree.editing == .rename(path: row.node.path) {
                                FileNameField(node: row.node, depth: row.depth, commit: commit, cancel: { tree.editing = nil })
                            } else {
                                FileRow(
                                    node: row.node,
                                    depth: row.depth,
                                    expanded: tree.expanded.contains(row.node.path),
                                    selected: tree.selectedPath == row.node.path,
                                    statusCode: changes.files[row.node.path],
                                    containsChanges: changes.folders.contains(row.node.path),
                                    localActions: !project.isRemote,
                                    open: { open(row.node) },
                                    perform: { action in appState.reveal(path: row.node.path, in: project, action: action) },
                                    operate: { operation in operate(operation, on: row.node) }
                                )
                                .equatable()
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .rightClickMenu {
                        MenuEntry("New file…", icon: Icons.newFile) { tree.beginCreate(in: "", isDirectory: false) }
                        MenuEntry("New folder…", icon: Icons.projects) { tree.beginCreate(in: "", isDirectory: true) }
                        MenuEntry.divider
                        treeMenu(tree)
                    }
                }
                .onChange(of: openPath, initial: true) { _, path in
                    guard let path else { return }
                    tree.follow(path)
                    // Only as far as needed: a file clicked in the tree stays put.
                    DispatchQueue.main.async { proxy.scrollTo(path) }
                }
            }
        }
        .background(Theme.canvas)
        .onAppear { tree.loadRootIfNeeded() }
        .onChange(of: project.gitStatus) { tree.reload() }
    }

    private func open(_ node: FileNode) {
        tree.selectedPath = node.path
        if node.isDirectory {
            withAnimation(.easeOut(duration: 0.15)) { tree.toggle(node) }
        } else {
            appState.reveal(path: node.path, in: project, action: .openInEditor)
        }
    }

    private func operate(_ operation: FileOperation, on node: FileNode) {
        let folder = node.isDirectory ? node.path : FileTreeModel.parent(of: node.path)
        switch operation {
        case .newFile: tree.beginCreate(in: folder, isDirectory: false)
        case .newFolder: tree.beginCreate(in: folder, isDirectory: true)
        case .rename: tree.beginRename(node)
        case .duplicate: appState.duplicateEntry(node, in: project)
        case .delete: appState.deleteEntry(node, in: project)
        }
    }

    /// Return in the name field: creates the entry or renames the row.
    private func commit(_ typed: String) {
        guard let edit = tree.editing else { return }
        tree.editing = nil
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch edit {
        case .create(let parent, let isDirectory):
            appState.createEntry(named: name, in: parent, isDirectory: isDirectory, project: project)
        case .rename(let path):
            appState.renameEntry(at: path, to: name, in: project)
        }
    }
}

/// What works on the whole tree: "…" in its header, right click beside the rows.
@MainActor
@MenuBuilder
private func treeMenu(_ tree: FileTreeModel) -> [MenuEntry] {
    MenuEntry("Collapse all folders", icon: "chevrons-down-up") {
        withAnimation(.easeOut(duration: 0.15)) { tree.collapseAll() }
    }
    .disabled(tree.expanded.isEmpty)
    MenuEntry("Reload files", icon: Icons.refresh) { tree.reload() }
}

/// The project's name, New file and New folder; "…" shows under the pointer.
private struct FileTreeHeader: View {
    let project: ProjectState
    let tree: FileTreeModel

    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: project.isRemote ? project.locationLabel : project.name)
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(project.locationLabel)
            Spacer(minLength: 4)
            MenuButton(alignment: .trailing) {
                treeMenu(tree)
            } label: {
                Image(icon: Icons.more)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .opacity(hovering ? 1 : 0)
            .help("More")
            .accessibilityLabel("More for the files")
            IconButton(Icons.newChat, label: "New file", size: 11.5) {
                tree.beginCreate(in: tree.creationTarget, isDirectory: false)
            }
            IconButton("folder-plus", label: "New folder", size: 11.5) {
                tree.beginCreate(in: tree.creationTarget, isDirectory: true)
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 5)
        .frame(height: 38)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// What the context menu does to an entry besides the path actions.
enum FileOperation {
    case newFile, newFolder, rename, duplicate, delete
}

// MARK: - Operations

extension AppState {
    /// `file/create` of `name` (which may hold `/` for folders on the way)
    /// in `parent`; a new file opens in the Editor.
    func createEntry(named name: String, in parent: String, isDirectory: Bool, project: ProjectState) {
        let name = name.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !name.isEmpty else { return }
        Task {
            do {
                let entry = try await project.backend.fileCreate(projectId: project.id, path: parent.isEmpty ? name : parent + "/" + name, directory: isDirectory)
                project.fileTree.reveal(entry.path)
                if !entry.isDir { openInEditor(path: entry.path, in: project) }
                scheduleGitRefresh(project)
            } catch {
                fileOperationFailed("Could not create \(name)", error)
            }
        }
    }

    /// `file/move` within the entry's folder; open documents follow.
    func renameEntry(at path: String, to name: String, in project: ProjectState) {
        let parent = FileTreeModel.parent(of: path)
        let oldName = (path as NSString).lastPathComponent
        guard name != oldName else { return }
        guard !name.contains("/") else {
            toasts.show("A name cannot contain “/”.", kind: .error)
            return
        }
        Task {
            do {
                let entry = try await project.backend.fileMove(projectId: project.id, from: path, to: parent.isEmpty ? name : parent + "/" + name)
                documentsMoved(from: path, to: entry.path, in: project)
                project.fileTree.entryMoved(from: path, to: entry.path)
                scheduleGitRefresh(project)
            } catch {
                fileOperationFailed("Could not rename \(oldName)", error)
            }
        }
    }

    /// `file/copy` to "name copy" beside the original.
    func duplicateEntry(_ node: FileNode, in project: ProjectState) {
        Task {
            do {
                let entry = try await project.backend.fileCopy(projectId: project.id, from: node.path)
                project.fileTree.reveal(entry.path)
                scheduleGitRefresh(project)
            } catch {
                fileOperationFailed("Could not duplicate \(node.name)", error)
            }
        }
    }

    /// Asks, then moves a local entry to the Trash; on a remote host there
    /// is none, so `file/delete` removes it for good.
    func deleteEntry(_ node: FileNode, in project: ProjectState) {
        let alert = NSAlert()
        if project.isRemote {
            alert.alertStyle = .warning
            alert.messageText = "Delete “\(node.name)”?"
            alert.informativeText = (node.isDirectory ? "The folder and everything in it are" : "The file is") + " deleted from \(project.host?.displayName ?? "the remote host") for good. This cannot be undone."
            alert.addButton(withTitle: "Delete")
        } else {
            alert.messageText = "Move “\(node.name)” to the Trash?"
            alert.informativeText = node.isDirectory ? "The folder and everything in it can be put back from the Trash." : "The file can be put back from the Trash."
            alert.addButton(withTitle: "Move to Trash")
        }
        alert.buttons.first?.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            do {
                if project.isRemote {
                    try await project.backend.fileDelete(projectId: project.id, path: node.path)
                } else {
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: project.root).appendingPathComponent(node.path), resultingItemURL: nil)
                }
                documentsDeleted(at: node.path, in: project)
                if project.fileTree.selectedPath == node.path { project.fileTree.selectedPath = nil }
                project.fileTree.reload()
                scheduleGitRefresh(project)
            } catch {
                fileOperationFailed("Could not delete \(node.name)", error)
            }
        }
    }

    private func fileOperationFailed(_ what: String, _ error: Error) {
        toasts.show("\(what): \(error.localizedDescription)", kind: .error, details: error.localizedDescription)
    }
}

// MARK: - Name field

/// The row whose name is being typed: a new entry's blank row, or the row
/// being renamed. Return commits, Escape or clicking elsewhere cancels.
private struct FileNameField: View {
    var node: FileNode
    var depth: Int
    var commit: (String) -> Void
    var cancel: () -> Void

    @State private var name = ""
    @FocusState private var focused: Bool
    /// Focus arrives a beat after the row appears; losing it before then is not a cancel.
    @State private var wasFocused = false

    var body: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 11)
            Image(icon: node.isDirectory ? Icons.folder : Icons.fileType(name))
                .font(.system(size: 11.5))
                .foregroundStyle(node.isDirectory ? Theme.textSecondary : Theme.textTertiary)
                .frame(width: 14)
            TextField(node.isDirectory ? "Folder name" : "File name", text: $name)
                .textFieldStyle(.plain)
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textPrimary)
                .focused($focused)
                .onSubmit { commit(name) }
                .onExitCommand(perform: cancel)
                .padding(.horizontal, 4)
                .frame(height: 20)
                .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent, lineWidth: 1))
        }
        .padding(.leading, 8 + CGFloat(depth) * 14)
        .padding(.trailing, 4)
        .frame(height: 26)
        .onAppear {
            name = node.name
            focused = true
        }
        .onChange(of: focused) {
            if focused { wasFocused = true } else if wasFocused { cancel() }
        }
        .accessibilityLabel(node.name.isEmpty ? (node.isDirectory ? "New folder name" : "New file name") : "Rename \(node.name)")
    }
}

// MARK: - Row

private struct FileRow: View, Equatable {
    var node: FileNode
    var depth: Int
    var expanded: Bool
    var selected: Bool
    var statusCode: String?
    var containsChanges: Bool
    /// Finder and the default editor can reach the file (a local project).
    var localActions: Bool = true
    var open: () -> Void
    var perform: (PathAction) -> Void
    var operate: (FileOperation) -> Void

    @State private var hovering = false

    /// Rows are compared on what they draw, so toggling one folder or a git
    /// status change rebuilds only the rows it changed (the closures carry
    /// nothing but the node).
    static func == (lhs: FileRow, rhs: FileRow) -> Bool {
        lhs.node == rhs.node && lhs.depth == rhs.depth && lhs.expanded == rhs.expanded
            && lhs.selected == rhs.selected && lhs.statusCode == rhs.statusCode && lhs.containsChanges == rhs.containsChanges
            && lhs.localActions == rhs.localActions
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(icon: expanded ? Icons.chevronDown : Icons.chevronRight)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 11)
                    .opacity(node.isDirectory ? 1 : 0)
                Image(icon: node.isDirectory ? (expanded ? "folder-open" : Icons.folder) : Icons.fileType(node.name))
                    .font(.system(size: 11.5))
                    .foregroundStyle(node.isDirectory ? Theme.textSecondary : Theme.textTertiary)
                    .frame(width: 14)
                Text(verbatim: node.name)
                    .font(.app(size: 13, weight: selected && !node.isDirectory ? .medium : .regular))
                    .foregroundStyle(selected || statusCode != nil ? Theme.textPrimary : Theme.textSecondary)
                    .strikethrough(statusCode == "D")
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let statusCode {
                    Text(verbatim: statusCode == "?" ? "U" : statusCode)
                        .font(Theme.Font.caption)
                        .foregroundStyle(ChangesStatus.tint(for: statusCode))
                } else if containsChanges {
                    Circle()
                        .fill(Theme.warning)
                        .frame(width: 5, height: 5)
                        .padding(.trailing, 2)
                }
            }
            .padding(.leading, 8 + CGFloat(depth) * 14)
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(selected || hovering ? Theme.surfaceRaised : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .rightClickMenu {
            MenuEntry("New file…", icon: Icons.newFile) { operate(.newFile) }
            MenuEntry("New folder…", icon: Icons.projects) { operate(.newFolder) }
            MenuEntry.divider
            if statusCode != nil {
                MenuEntry("Show in Changes", icon: Icons.changes) { perform(.showInChanges) }
            }
            if !node.isDirectory {
                MenuEntry("Open in Editor", icon: Icons.editor) { perform(.openInEditor) }
                if localActions {
                    MenuEntry("Open in default app", icon: Icons.openFull) { perform(.openWithEditor) }
                }
            }
            if localActions {
                MenuEntry("Reveal in Finder", icon: Icons.reveal) { perform(.revealInFinder) }
            }
            MenuEntry.divider
            MenuEntry("Copy path", icon: Icons.copy) { perform(.copyPath) }
            MenuEntry("Copy relative path", icon: Icons.copy) { perform(.copyRelativePath) }
            MenuEntry.divider
            MenuEntry("Rename…", icon: Icons.edit) { operate(.rename) }
            MenuEntry("Duplicate", icon: "copy-plus") { operate(.duplicate) }
            MenuEntry.divider
            MenuEntry(localActions ? "Move to Trash" : "Delete…", icon: Icons.trash, isDestructive: true) { operate(.delete) }
        }
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private var accessibilityText: String {
        var text = node.isDirectory ? "Folder \(node.name), \(expanded ? "expanded" : "collapsed")" : node.name
        if let statusCode { text += ", \(ChangesStatus.label(for: statusCode))" }
        else if containsChanges { text += ", contains changes" }
        return text
    }
}
