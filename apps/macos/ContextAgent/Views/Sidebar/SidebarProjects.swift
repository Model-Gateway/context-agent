import SwiftUI

/// A row of the sidebar's project lists: an open project with its worktrees,
/// a folder still opening shown as a loading row, or a pinned recent that is
/// not open.
enum SidebarProjectEntry: Identifiable {
    case open(ProjectState)
    case opening(String)
    case pinned(RecentProject)

    var id: String {
        switch self {
        case .open(let project): return project.id
        case .opening(let path): return "opening:" + path
        case .pinned(let recent): return "pinned:" + recent.id
        }
    }

    /// `ProjectState.key`: what the order is remembered by.
    @MainActor var key: String {
        switch self {
        case .open(let project): return project.key
        case .opening(let path): return path
        case .pinned(let recent): return recent.id
        }
    }
}

extension AppState {
    /// The project rows of one host (nil: local): the open projects with the
    /// folders still opening slotted in at their remembered launch position
    /// (new opens go last), so rows fill in place, then the pinned recents
    /// that are not open; all in the order they were dragged into.
    func sidebarProjects(on hostId: UUID?) -> [SidebarProjectEntry] {
        var entries = topLevelProjects(on: hostId).map(SidebarProjectEntry.open)
        for path in pendingProjectPaths where RemoteProjectRef(encoded: path)?.hostId == hostId {
            let rank = restoreRank(of: path)
            let index = entries.firstIndex { restoreRank(of: $0.key) > rank } ?? entries.endIndex
            entries.insert(.opening(path), at: index)
        }
        let open = Set(projects.map(\.key)).union(openingProjectPaths)
        entries += recents.pinned.filter { $0.hostId == hostId && !open.contains($0.id) }.map(SidebarProjectEntry.pinned)
        return SidebarOrder.arrange(entries, by: preferences.projectOrder[Self.orderKey(hostId)] ?? []) { $0.key }
    }

    /// A project row was dropped at `index` of `sidebarProjects(on:)`.
    func moveSidebarProject(_ id: String, to index: Int, on hostId: UUID?) {
        let entries = sidebarProjects(on: hostId)
        guard let key = entries.first(where: { $0.id == id })?.key else { return }
        let keys = SidebarOrder.moved(entries.map(\.key), key: key, to: index)
        let old = preferences.projectOrder[Self.orderKey(hostId)] ?? []
        preferences.projectOrder[Self.orderKey(hostId)] = SidebarOrder.merge(keys, into: old)
    }

    private static func orderKey(_ hostId: UUID?) -> String { hostId?.uuidString ?? "local" }

    /// The project's chats as the sidebar lists them: newest first, or as
    /// they were dragged, with the ones started since on top.
    func sidebarChats(of project: ProjectState) -> [SessionSummary] {
        SidebarOrder.arrange(project.sessions, by: preferences.chatOrder[project.key] ?? [], newFirst: true) { $0.id }
    }

    /// A chat was dropped at `index` of `sidebarChats(of:)`.
    func moveSidebarChat(_ id: String, to index: Int, in project: ProjectState) {
        preferences.chatOrder[project.key] = SidebarOrder.moved(sidebarChats(of: project).map(\.id), key: id, to: index)
    }
}

/// The project rows of one host, or the local ones, draggable to another place.
struct SidebarProjectRows: View {
    var entries: [SidebarProjectEntry]
    var hostId: UUID?
    /// The last place a row may take, while the rest is folded away.
    var lastTarget: Int?

    @Environment(AppState.self) private var appState

    var body: some View {
        ReorderableRows(rows: entries, lastTarget: lastTarget, height: height) { id, index in
            appState.moveSidebarProject(id, to: index, on: hostId)
        } content: { entry in
            VStack(alignment: .leading, spacing: ReorderDrag.spacing) {
                switch entry {
                case .open(let project):
                    ProjectRow(project: project)
                    ForEach(appState.visibleWorktrees(of: project)) { worktree in
                        WorktreeRow(project: worktree)
                    }
                case .opening(let path):
                    OpeningProjectRow(path: path)
                case .pinned(let recent):
                    PinnedRecentRow(recent: recent)
                }
            }
            .padding(.leading, hostId == nil ? 0 : 14)
        }
    }

    /// A project moves with its worktree rows.
    private func height(_ entry: SidebarProjectEntry) -> CGFloat {
        guard case .open(let project) = entry else { return SidebarFold.rowHeight }
        let rows = CGFloat(1 + appState.visibleWorktrees(of: project).count)
        return rows * SidebarFold.rowHeight + (rows - 1) * ReorderDrag.spacing
    }
}
