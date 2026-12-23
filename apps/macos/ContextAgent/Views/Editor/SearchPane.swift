import SwiftUI

/// Find in files for the editor's left pane: the query and what `files/grep`
/// found, kept with the project's open files so that switching panes loses neither.
@MainActor
@Observable
final class FileSearch {
    struct Group: Identifiable, Equatable {
        let path: String
        var matches: [FileMatch]
        var id: String { path }
    }

    var query = ""
    private(set) var groups: [Group] = []
    /// The query `groups` answers.
    private(set) var answered = ""
    private(set) var truncated = false
    private(set) var searching = false
    private(set) var error: String?
    /// Files whose matches are folded away.
    var collapsed: Set<String> = []
    /// The match opened last.
    var opened: FileMatch?
    /// Bumped to put the cursor in the field (⌘⇧F).
    var focusRequest = 0

    @ObservationIgnored private var task: Task<Void, Never>?

    static let minimumLength = 2

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var matchCount: Int { groups.reduce(0) { $0 + $1.matches.count } }

    /// Searches a moment after the last keystroke; the previous results stay
    /// up until the answer, so the list does not blink.
    func run(in project: ProjectState, after delay: UInt64 = 150_000_000) {
        task?.cancel()
        let query = trimmedQuery
        guard query.count >= Self.minimumLength else {
            searching = false
            groups = []
            answered = ""
            truncated = false
            error = nil
            return
        }
        searching = true
        task = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            do {
                let found = try await project.backend.filesGrep(projectId: project.id, query: query, limit: 500, perFile: 100)
                guard !Task.isCancelled else { return }
                groups = Self.grouped(found.matches)
                truncated = found.truncated
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                groups = []
                truncated = false
                self.error = error.localizedDescription
            }
            if query != answered { collapsed = [] }
            answered = query
            searching = false
        }
    }

    /// By file, in the order they were found.
    static func grouped(_ matches: [FileMatch]) -> [Group] {
        var groups: [Group] = []
        var index: [String: Int] = [:]
        for match in matches {
            if let existing = index[match.path] {
                groups[existing].matches.append(match)
            } else {
                index[match.path] = groups.count
                groups.append(Group(path: match.path, matches: [match]))
            }
        }
        return groups
    }
}

/// The search field over the matching lines, grouped by file.
struct SearchPane: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    @Bindable var search: FileSearch

    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Search")
                    .font(.app(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                Spacer(minLength: 0)
                if search.searching {
                    BrailleSpinner(size: 11, tint: Theme.textTertiary)
                        .accessibilityLabel("Searching")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            SearchField("Find in files…", text: $search.query) { openFirst() }
                .focused($focused)
                .padding(.horizontal, 10)
            if let summary {
                Text(summary)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
            }
            results
        }
        .onAppear {
            focused = true
            if search.trimmedQuery != search.answered { search.run(in: project, after: 0) }
        }
        .onChange(of: search.focusRequest) { focused = true }
        .onChange(of: search.query) { search.run(in: project) }
        // Files were saved, or the agent edited them.
        .onChange(of: project.gitStatus) {
            if !search.answered.isEmpty { search.run(in: project, after: 0) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search in files")
    }

    private var summary: String? {
        if let error = search.error { return "The search failed: \(error)" }
        guard !search.answered.isEmpty else { return nil }
        guard !search.groups.isEmpty else { return "No results" }
        let count = search.matchCount
        let files = search.groups.count
        return "\(search.truncated ? "First " : "")\(count) result\(count == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")"
    }

    private var results: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(search.groups) { group in
                    let isCollapsed = search.collapsed.contains(group.path)
                    SearchFileRow(path: group.path, count: group.matches.count, isCollapsed: isCollapsed) {
                        if isCollapsed { search.collapsed.remove(group.path) } else { search.collapsed.insert(group.path) }
                    }
                    if !isCollapsed {
                        ForEach(group.matches, id: \.self) { match in
                            SearchMatchRow(match: match, isSelected: match == search.opened) { open(match) }
                        }
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
    }

    private func open(_ match: FileMatch) {
        search.opened = match
        appState.openInEditor(path: match.path, line: match.line, selecting: (match.column, match.length), in: project)
    }

    /// Return in the field, once the results are those of what it says.
    private func openFirst() {
        guard search.answered == search.trimmedQuery, let match = search.groups.first?.matches.first else { return }
        open(match)
    }
}

private struct SearchFileRow: View {
    let path: String
    let count: Int
    let isCollapsed: Bool
    let toggle: () -> Void

    var body: some View {
        let name = (path as NSString).lastPathComponent
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(icon: isCollapsed ? Icons.chevronRight : Icons.chevronDown)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 11)
                Image(icon: Icons.fileType(path))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 14)
                Text(verbatim: name)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Text(verbatim: FileTreeModel.parent(of: path))
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                Text(verbatim: "\(count)")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .hoverHighlight(radius: 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(path)
        .accessibilityLabel("\(path), \(count) result\(count == 1 ? "" : "s"), \(isCollapsed ? "collapsed" : "expanded")")
    }
}

private struct SearchMatchRow: View {
    let match: FileMatch
    let isSelected: Bool
    let open: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            Text(line)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 25)
                .padding(.trailing, 8)
                .frame(height: 24)
                .background(isSelected || hovering ? Theme.surfaceRaised : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Line \(match.line): \(match.text)")
        .accessibilityLabel("Line \(match.line): \(match.text)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    /// The matching part set off, with little enough before it to stay in a narrow pane.
    private var line: AttributedString {
        let text = match.text as NSString
        let start = min(max(0, match.highlightStart), text.length)
        let end = min(max(start, match.highlightEnd), text.length)
        let lead = 12
        let from = start > lead + 6 ? text.rangeOfComposedCharacterSequence(at: start - lead).location : 0
        var before = AttributedString((from > 0 ? "…" : "") + text.substring(with: NSRange(location: from, length: start - from)))
        var found = AttributedString(text.substring(with: NSRange(location: start, length: end - start)))
        var after = AttributedString(text.substring(from: end))
        before.foregroundColor = Theme.textSecondary
        after.foregroundColor = Theme.textSecondary
        found.foregroundColor = Theme.textPrimary
        found.backgroundColor = Theme.accentSoft
        var line = before + found + after
        line.font = Theme.Font.monoSmall
        return line
    }
}
