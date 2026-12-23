import SwiftUI
import AppKit

/// ⌘K and ⌘⇧F (ARCHITECTURE.md "Command palette"): a floating panel over
/// the window with a search field, "Chats" (titles plus the project's task
/// objectives / summaries from `ProjectState.tasks`, matched snippet,
/// relative time), "Actions" (New chat, Open project…, Switch model…,
/// Find in files…, Rebuild index, Toggle inspector, Run doctor, Settings…)
/// and, from two typed characters on, the selected project's "Files" (names,
/// `files/search`) and "Code" (matching lines, `files/grep`), which open in
/// the Editor. `AppState.paletteMode` orders them: chats and actions first
/// (⌘K), or code and files first (⌘⇧F, Find in Files). ↑↓ move, Return
/// activates, Esc closes (also handled by the AppCommands key monitor).
struct CommandPalette: View {
    @Environment(AppState.self) private var appState
    @State private var query = ""
    @State private var selection = 0
    /// The row ↑↓ or the pointer chose, kept selected when the files' rows
    /// arrive around it.
    @State private var selectedId: String?
    /// What the backend found in the project's files for a query.
    @State private var found = FileSearchResults()
    /// A file search for the current query is on its way.
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    /// Bumped by ↑↓ and typing; only these scroll the selection into view
    /// (hover selects without scrolling, so the list never moves under the cursor).
    @State private var scrollRequest = 0
    /// Screen location of the last hover that changed the selection; a hover
    /// at the same spot comes from rows scrolling under a still cursor.
    @State private var lastHoverLocation: CGPoint?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let results = results(for: query)
        ZStack(alignment: .top) {
            Color.black.opacity(0.18)
                .ignoresSafeArea()
                .onTapGesture { close() }
                .accessibilityHidden(true)
            panel(results)
                .padding(.top, 72)
        }
        .onChange(of: query) { _, _ in
            selection = 0
            selectedId = nil
            scrollRequest += 1
            searchFiles()
        }
        .onChange(of: appState.paletteMode) { _, _ in
            selection = 0
            selectedId = nil
            scrollRequest += 1
            searchFiles()
        }
        .onChange(of: found) { _, _ in
            // Rows arrived above or below the chosen one: it stays chosen.
            // An untouched selection stays on the first row.
            let rows = self.results(for: query)
            if let selectedId, let index = rows.firstIndex(where: { $0.id == selectedId }) {
                selection = index
            } else {
                selection = 0
            }
        }
        .onAppear {
            if !appState.paletteSeed.isEmpty {
                query = appState.paletteSeed
                appState.paletteSeed = ""
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                searchFocused = true
            }
        }
        .onDisappear { searchTask?.cancel() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command palette")
    }

    // MARK: - Panel

    private func panel(_ results: [PaletteRow]) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Metrics.radiusLarge, style: .continuous)
        return VStack(spacing: 0) {
            searchField(results)
                .padding(12)
            Rectangle()
                .fill(Theme.border)
                .frame(height: 1)
                .accessibilityHidden(true)
            if results.isEmpty {
                Text(searching ? "Searching…" : "No chats, files or actions match “\(query.trimmingCharacters(in: .whitespaces))”")
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textTertiary)
                    .padding(24)
            } else {
                list(results)
                    .frame(height: listHeight(results))
            }
            footer
        }
        // Find in Files shows lines of code: a little more room for them.
        .frame(width: appState.paletteMode == .files ? 640 : 560)
        .background(Theme.surface, in: shape)
        .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
        .floatingShadow()
        .shadow(color: Color.black.opacity(0.12), radius: 30, x: 0, y: 16)
    }

    private func searchField(_ results: [PaletteRow]) -> some View {
        HStack(spacing: 8) {
            Image(icon: Icons.search)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .accessibilityHidden(true)
            TextField(appState.paletteMode == .files ? "Find in files…" : "Search chats, files and actions…", text: $query)
                .textFieldStyle(.plain)
                .font(.app(size: 16))
                .foregroundStyle(Theme.textPrimary)
                .focused($searchFocused)
                .onSubmit { submit(results) }
                .onKeyPress(.downArrow) {
                    move(1, in: results)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    move(-1, in: results)
                    return .handled
                }
                .onKeyPress(.escape) {
                    close()
                    return .handled
                }
                .onExitCommand { close() }
                .accessibilityLabel(appState.paletteMode == .files ? "Find in files" : "Search chats, files and actions")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(icon: Icons.clear)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
            Text("esc")
                .kbd()
                .accessibilityHidden(true)
        }
    }

    private func list(_ results: [PaletteRow]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // Not lazy: rows differ in height (with or without a snippet),
                // and a lazy stack re-measured them while scrolling, which made
                // the scroll stall and jump.
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, row in
                        if index == 0 || results[index - 1].section != row.section {
                            sectionHeader(row.section)
                        }
                        PaletteRowView(row: row, isSelected: index == selection) {
                            let location = NSEvent.mouseLocation
                            guard location != lastHoverLocation else { return }
                            lastHoverLocation = location
                            selection = index
                            selectedId = row.id
                        } activate: {
                            activate(row)
                        }
                        .id(row.id)
                    }
                }
                .padding(8)
            }
            .onChange(of: scrollRequest) { _, _ in
                guard results.indices.contains(selection) else { return }
                proxy.scrollTo(results[selection].id, anchor: nil)
            }
        }
    }

    /// Hugs the results (rows ≈ 46 pt, one-line rows ≈ 39 pt, headers ≈ 26 pt)
    /// up to 420 pt, then scrolls.
    private func listHeight(_ results: [PaletteRow]) -> CGFloat {
        let sections = Set(results.map(\.section)).count
        let rows = results.reduce(CGFloat(0)) { $0 + ($1.snippet == nil ? 39 : 46) }
        return min(420, rows + CGFloat(sections) * 26 + 16)
    }

    private func sectionHeader(_ section: PaletteRow.Section) -> some View {
        Text(section.title)
            .font(.app(size: 11, weight: .semibold))
            .foregroundStyle(Theme.textTertiary)
            .textCase(.uppercase)
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            hint("↑↓", "navigate")
            hint("↩", "open")
            hint("esc", "close")
            Spacer(minLength: 0)
            fileSearchStatus
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .hairline(.top)
        .accessibilityHidden(true)
    }

    /// What the search of the project's files is doing or found.
    @ViewBuilder
    private var fileSearchStatus: some View {
        if searching {
            HStack(spacing: 6) {
                BrailleSpinner(size: 10, tint: Theme.textTertiary)
                Text("Searching…")
            }
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.textTertiary)
        } else if let status = fileSearchSummary {
            Text(status)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private var fileSearchSummary: String? {
        if appState.paletteMode == .files, appState.selectedProject == nil { return "Open a project to search its files" }
        let count = shownFileResults?.matches.count ?? 0
        guard count > 0 else { return nil }
        if shownFileResults?.truncated == true { return "First \(count) matches in files" }
        return count == 1 ? "1 match in files" : "\(count) matches in files"
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key).kbd()
            Text(label)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    // MARK: - Navigation

    private func move(_ delta: Int, in results: [PaletteRow]) {
        let count = results.count
        guard count > 0 else { return }
        selection = ((selection + delta) % count + count) % count
        selectedId = results[selection].id
        scrollRequest += 1
    }

    /// Return. In Find in Files it waits for the search under way: the
    /// first row is about to be the first match, not the chat shown now.
    private func submit(_ results: [PaletteRow]) {
        if appState.paletteMode == .files, searching { return }
        activate(selected(in: results))
    }

    private func selected(in results: [PaletteRow]) -> PaletteRow? {
        results.indices.contains(selection) ? results[selection] : results.first
    }

    private func close() {
        appState.paletteVisible = false
        appState.composerFocusToken += 1
    }

    private func activate(_ row: PaletteRow?) {
        guard let row else { return }
        if case .action(.findInFiles) = row.kind, !appState.isEditorMode {
            // Stays open: the same field now lists code first.
            appState.paletteMode = .files
            searchFocused = true
            return
        }
        close()
        switch row.kind {
        case .chat(let projectId, let sessionId):
            appState.select(project: projectId, restoreSession: false)
            Task { await appState.select(session: sessionId) }
        case .action(let action):
            run(action)
        case .file(let projectId, let path):
            guard let project = appState.project(for: projectId) else { return }
            appState.openInEditor(path: path, in: project)
        case .match(let projectId, let match):
            guard let project = appState.project(for: projectId) else { return }
            appState.openInEditor(path: match.path, line: match.line, selecting: (match.column, match.length), in: project)
        }
    }

    private func run(_ action: PaletteAction) {
        switch action {
        case .newChat:
            appState.newChat()
        case .newWorktree:
            appState.newWorktreeChat()
        case .openProject:
            Task { await appState.chooseProject() }
        case .switchModel:
            if !appState.modelPickerVisible { appState.toggleModelPicker() }
        case .findInFiles:
            AppCommands.findInFiles(appState: appState)
        case .rebuildIndex:
            Task { await appState.rebuildIndex() }
        case .toggleInspector:
            appState.toggleRightPane()
        case .runDoctor:
            if appState.selectedProject != nil { appState.sidebarItem = .project }
            Task { await appState.runDoctor(probe: false) }
        case .settings:
            appState.openSettings()
        }
    }

    // MARK: - Results

    private func results(for query: String) -> [PaletteRow] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let chats = chatRows(query: trimmed)
        let actions = actionRows(query: trimmed)
        let files = fileRows()
        let code = codeRows()
        switch appState.paletteMode {
        case .all: return chats + actions + files + code
        case .files: return code + files + chats + actions
        }
    }

    // MARK: - Files and code

    /// Typed characters before the project's files are searched.
    private static let fileSearchMinimum = 2

    /// The last answer, while it is still about the selected project and
    /// there is a query to match: it stays up while the next one is on its
    /// way, so the rows do not blink on every keystroke.
    private var shownFileResults: FileSearchResults? {
        guard found.projectId == appState.selectedProjectId, query.trimmingCharacters(in: .whitespacesAndNewlines).count >= Self.fileSearchMinimum else { return nil }
        return found
    }

    private func fileRows() -> [PaletteRow] {
        guard let found = shownFileResults else { return [] }
        return found.files.map { path -> PaletteRow in
            let directory = (path as NSString).deletingLastPathComponent
            return PaletteRow(id: "file-\(path)", section: .files, title: (path as NSString).lastPathComponent, snippet: nil, trailing: directory.isEmpty ? nil : directory, subtitle: nil, systemImage: Icons.file, kind: .file(projectId: found.projectId, path: path))
        }
    }

    private func codeRows() -> [PaletteRow] {
        guard let found = shownFileResults else { return [] }
        return found.matches.map { match in
            let name = (match.path as NSString).lastPathComponent
            let directory = (match.path as NSString).deletingLastPathComponent
            return PaletteRow(id: "match-\(match.path):\(match.line)", section: .code, title: "\(name):\(match.line)", snippet: match.text, trailing: directory.isEmpty ? nil : directory, subtitle: nil, systemImage: Icons.editor, kind: .match(projectId: found.projectId, match: match), highlight: match.highlightStart..<max(match.highlightStart, match.highlightEnd))
        }
    }

    /// Asks the backend for the files and lines matching the query, a
    /// moment after the last keystroke. Only the answer to the latest
    /// request is shown (`files/grep` cuts a superseded search short).
    private func searchFiles() {
        searchTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.fileSearchMinimum, let project = appState.selectedProject else {
            searching = false
            if found != FileSearchResults() { found = FileSearchResults() }
            return
        }
        let filesFirst = appState.paletteMode == .files
        searching = true
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled else { return }
            async let names = project.backend.filesSearch(projectId: project.id, query: trimmed, limit: 8)
            async let lines = project.backend.filesGrep(projectId: project.id, query: trimmed, limit: filesFirst ? 60 : 12, perFile: filesFirst ? 5 : 3)
            let files = Self.namedFiles((try? await names) ?? [], query: trimmed)
            let grep = try? await lines
            guard !Task.isCancelled else { return }
            found = FileSearchResults(query: trimmed, projectId: project.id, files: files, matches: grep?.matches ?? [], truncated: grep?.truncated ?? false)
            searching = false
        }
    }

    /// `files/search` also returns paths that merely hold the query's
    /// characters in order, which suits `@` completion; next to matching
    /// code only files named like the query belong: it is part of the path,
    /// or its characters run through the file name.
    static func namedFiles(_ paths: [String], query: String, limit: Int = 5) -> [String] {
        let needle = query.lowercased()
        return Array(paths.filter { path in
            path.lowercased().contains(needle) || ModelCatalog.fuzzyMatch(query, in: (path as NSString).lastPathComponent) != nil
        }.prefix(limit))
    }

    private func chatRows(query: String) -> [PaletteRow] {
        let multipleProjects = appState.projects.count > 1
        var scored: [(row: PaletteRow, score: Int, date: Date)] = []
        for project in appState.projects {
            let tasksBySession = Dictionary(grouping: project.tasks, by: { $0.sessionId ?? "" })
            for session in project.sessions {
                let tasks = tasksBySession[session.id] ?? []
                let subtitle = multipleProjects ? project.name : nil
                if query.isEmpty {
                    guard project.id == appState.selectedProjectId else { continue }
                    let snippet = tasks.first.flatMap { $0.summary ?? $0.objective }
                    scored.append((PaletteRow(id: "chat-\(project.id)-\(session.id)", section: .chats, title: session.title, snippet: snippet.map { ChatState.clip($0, 90) }, trailing: TranscriptFormat.relative(session.updatedDate), subtitle: subtitle, systemImage: Icons.chat, kind: .chat(projectId: project.id, sessionId: session.id)), 0, session.updatedDate))
                    continue
                }
                var best = ModelCatalog.fuzzyMatch(query, in: session.title)?.score ?? -1
                var snippet: String?
                for task in tasks {
                    for text in [task.objective, task.summary ?? ""] where !text.isEmpty {
                        if let match = ModelCatalog.fuzzyMatch(query, in: text) {
                            // Task text matches rank slightly below title matches.
                            let score = match.score - 50
                            if score > best || (snippet == nil && best < 0) {
                                best = max(best, score)
                                snippet = Self.snippet(text, around: query)
                            }
                        }
                    }
                }
                guard best >= 0 else { continue }
                if snippet == nil, let first = tasks.first {
                    snippet = ChatState.clip(first.summary ?? first.objective, 90)
                }
                scored.append((PaletteRow(id: "chat-\(project.id)-\(session.id)", section: .chats, title: session.title, snippet: snippet, trailing: TranscriptFormat.relative(session.updatedDate), subtitle: subtitle, systemImage: Icons.chat, kind: .chat(projectId: project.id, sessionId: session.id)), best, session.updatedDate))
            }
        }
        if query.isEmpty {
            return scored.sorted { $0.date > $1.date }.prefix(8).map(\.row)
        }
        return scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.date > b.date
        }.prefix(12).map(\.row)
    }

    private func actionRows(query: String) -> [PaletteRow] {
        let hasProject = appState.selectedProject != nil
        let available = PaletteAction.allCases.filter { !$0.needsProject || hasProject }
        let rows = available.map { action in
            PaletteRow(id: "action-\(action.rawValue)", section: .actions, title: action.title, snippet: action.detail, trailing: action.shortcut, subtitle: nil, systemImage: action.systemImage, kind: .action(action))
        }
        guard !query.isEmpty else { return rows }
        return rows.compactMap { row -> (PaletteRow, Int)? in
            let text = row.title + " " + (row.snippet ?? "")
            guard let match = ModelCatalog.fuzzyMatch(query, in: text) else { return nil }
            return (row, match.score)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    /// A ~90 character window of `text` around the first occurrence of `query`.
    static func snippet(_ text: String, around query: String) -> String {
        let collapsed = ChatState.clip(text, 400)
        guard let range = collapsed.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return ChatState.clip(collapsed, 90)
        }
        let lead = 30
        var start = range.lowerBound
        var steps = 0
        while start > collapsed.startIndex, steps < lead {
            start = collapsed.index(before: start)
            steps += 1
        }
        var window = String(collapsed[start...])
        if start > collapsed.startIndex { window = "…" + window }
        return ChatState.clip(window, 90)
    }
}

// MARK: - Rows

/// One answer of the backend's file search.
private struct FileSearchResults: Equatable {
    var query = ""
    var projectId = ""
    /// `files/search`: paths named like the query.
    var files: [String] = []
    /// `files/grep`: lines containing it.
    var matches: [FileMatch] = []
    var truncated = false
}

private enum PaletteAction: String, CaseIterable {
    case newChat, newWorktree, openProject, switchModel, findInFiles, rebuildIndex, toggleInspector, runDoctor, settings

    var title: String {
        switch self {
        case .newChat: return "New chat"
        case .newWorktree: return "New chat in a worktree"
        case .openProject: return "Open project…"
        case .switchModel: return "Switch model…"
        case .findInFiles: return "Find in files…"
        case .rebuildIndex: return "Rebuild index"
        case .toggleInspector: return "Toggle inspector"
        case .runDoctor: return "Run doctor"
        case .settings: return "Settings…"
        }
    }

    var detail: String {
        switch self {
        case .newChat: return "Start an empty chat in the selected project"
        case .newWorktree: return "A second checkout of the repository, so tasks run side by side"
        case .openProject: return "Choose a repository folder"
        case .switchModel: return "Pick the project's model"
        case .findInFiles: return "Search the text of the project's files"
        case .rebuildIndex: return "Re-index the repository from scratch"
        case .toggleInspector: return "Show or hide the Run / Log pane"
        case .runDoctor: return "Check configuration, repository and provider"
        case .settings: return "General, Model, Permissions, Pricing, Appearance"
        }
    }

    var shortcut: String? {
        switch self {
        case .newChat: return "⌘N"
        case .newWorktree: return "⌘⇧N"
        case .openProject: return "⌘O"
        case .switchModel: return "⌘⇧M"
        case .findInFiles: return "⌘⇧F"
        case .rebuildIndex: return "⌘⇧R"
        case .toggleInspector: return "⌘⇧I"
        case .runDoctor: return nil
        case .settings: return "⌘,"
        }
    }

    var systemImage: String {
        switch self {
        case .newChat: return Icons.newChat
        case .newWorktree: return Icons.worktree
        case .openProject: return Icons.projects
        case .switchModel: return Icons.model
        case .findInFiles: return Icons.search
        case .rebuildIndex: return Icons.refresh
        case .toggleInspector: return Icons.inspector
        case .runDoctor: return Icons.doctor
        case .settings: return Icons.settings
        }
    }

    var needsProject: Bool {
        switch self {
        case .newChat, .newWorktree, .switchModel, .findInFiles, .rebuildIndex, .runDoctor: return true
        case .openProject, .toggleInspector, .settings: return false
        }
    }
}

private struct PaletteRow: Identifiable, Equatable {
    enum Section: Hashable {
        case chats, actions, files, code
        var title: String {
            switch self {
            case .chats: return "Chats"
            case .actions: return "Actions"
            case .files: return "Files"
            case .code: return "Code"
            }
        }
    }

    enum Kind: Equatable {
        case chat(projectId: String, sessionId: String)
        case action(PaletteAction)
        /// A file of the project, by name.
        case file(projectId: String, path: String)
        /// A line of a file containing the query.
        case match(projectId: String, match: FileMatch)
    }

    let id: String
    let section: Section
    let title: String
    let snippet: String?
    let trailing: String?
    let subtitle: String?
    let systemImage: String
    let kind: Kind
    /// UTF-16 range of `snippet` that matched (a line of code); the snippet
    /// is then set in the monospace font.
    var highlight: Range<Int>? = nil
}

private struct PaletteRowView: View {
    var row: PaletteRow
    var isSelected: Bool
    var hover: () -> Void
    var activate: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
        Button(action: activate) {
            HStack(spacing: 10) {
                Image(icon: row.systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: row.title)
                            .font(.app(size: 13.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if let subtitle = row.subtitle {
                            Chip(subtitle, systemImage: Icons.folder)
                        }
                        // A line of code runs the width of the row: its
                        // folder sits on the title's line instead of beside both.
                        if row.highlight != nil, let trailing = row.trailing {
                            Spacer(minLength: 8)
                            folder(trailing)
                        }
                    }
                    if let snippet = row.snippet {
                        if let highlight = row.highlight {
                            Text(Self.code(snippet, highlight: highlight))
                                .lineLimit(1)
                        } else {
                            Text(verbatim: snippet)
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }
                if row.highlight == nil {
                    Spacer(minLength: 8)
                    if let trailing = row.trailing {
                        if case .action = row.kind {
                            Text(trailing).kbd()
                        } else if case .file = row.kind {
                            folder(trailing)
                        } else {
                            Text(verbatim: trailing)
                                .font(Theme.Font.caption)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.surfaceRaised : Color.clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hover() }
        }
        .accessibilityLabel(row.snippet.map { "\(row.title). \($0)" } ?? row.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// The folder of a file, cut at its head when long (the end says more).
    private func folder(_ path: String) -> some View {
        Text(verbatim: path)
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.textTertiary)
            .lineLimit(1)
            .truncationMode(.head)
    }

    /// A line of code with the part that matched the query set off.
    static func code(_ line: String, highlight: Range<Int>) -> AttributedString {
        let text = line as NSString
        let start = min(max(0, highlight.lowerBound), text.length)
        let end = min(max(start, highlight.upperBound), text.length)
        var before = AttributedString(text.substring(to: start))
        var match = AttributedString(text.substring(with: NSRange(location: start, length: end - start)))
        var after = AttributedString(text.substring(from: end))
        before.foregroundColor = Theme.textTertiary
        after.foregroundColor = Theme.textTertiary
        match.foregroundColor = Theme.textPrimary
        before.font = Theme.Font.monoSmall
        after.font = Theme.Font.monoSmall
        match.font = Theme.Font.monoSmall.weight(.semibold)
        return before + match + after
    }
}

// MARK: - Preview

#Preview("Command palette") {
    let state = MainWindowPreview.appState()
    state.paletteVisible = true
    return ZStack {
        Theme.canvas
        CommandPalette()
    }
    .frame(width: 1000, height: 700)
    .environment(state)
}
