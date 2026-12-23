import AppKit

// What the project and the branch under the composer open
// (`ComposerStrip`); the Changes page's branch button opens the same list.

@MainActor
enum BranchMenu {
    /// The local branches, those only on a remote, and "New branch…". All
    /// off while the agent works: the backend refuses to switch then.
    @MenuBuilder
    static func entries(project: ProjectState, appState: AppState, newBranch: @escaping @MainActor () -> Void) -> [MenuEntry] {
        let current = project.branch
        if project.isRunning {
            MenuEntry.heading("Locked while the agent is working")
        } else {
            MenuEntry.heading(project.branches == nil ? "Loading branches…" : "Branches")
        }
        if let branches = project.branches {
            for branch in branches.local {
                MenuEntry(branch.name, icon: Icons.branch, isChecked: branch.name == current) {
                    guard branch.name != current else { return }
                    Task { await appState.checkout(branch.name, create: false, in: project) }
                }
                .disabled(project.isRunning)
            }
            let remoteOnly = branches.remote.filter { remote in !branches.local.contains { $0.name == remote.short } }
            for name in remoteNames(remoteOnly) {
                MenuEntry.heading("On \(name)")
                for remote in remoteOnly where remote.name.hasPrefix(name + "/") {
                    MenuEntry(remote.short, icon: Icons.branch) {
                        Task { await appState.checkout(remote.short, create: false, in: project) }
                    }
                    .disabled(project.isRunning)
                }
            }
        }
        MenuEntry.divider
        MenuEntry("New branch…", icon: Icons.stage, action: newBranch)
            .disabled(project.isRunning)
    }

    private static func remoteNames(_ branches: [GitRemoteBranch]) -> [String] {
        var names: [String] = []
        for branch in branches {
            let name = String(branch.name.dropLast(branch.short.count + 1))
            if !name.isEmpty, !names.contains(name) { names.append(name) }
        }
        return names
    }
}

@MainActor
enum ProjectMenu {
    private static let recentCount = 5

    /// The open projects with their worktrees, a few recent ones, and what
    /// can be done with the current folder. `isHome`: the composer is the
    /// home screen's, whose draft comes along.
    @MenuBuilder
    static func entries(project: ProjectState, isHome: Bool, appState: AppState) -> [MenuEntry] {
        MenuEntry.heading("Open projects")
        for other in ordered(appState) {
            MenuEntry(
                other.isWorktree ? other.worktreeLabel : other.name,
                icon: other.isWorktree ? Icons.worktree : other.isRemote ? Icons.remoteProject : Icons.folder,
                note: other.hostLabel, isChecked: other.id == project.id
            ) {
                guard other.id != project.id else { return }
                appState.select(project: other.id, restoreSession: !isHome)
                appState.showChat()
                if isHome { appState.moveDraft(from: project, to: other) }
            }
        }
        // Resolved: a folder chosen through a symlink is among the recents
        // by that path, and open by the real one.
        let open = Set(appState.projects.map { resolved($0.root, hostId: $0.host?.id) })
        let recents = appState.recentProjectCards.filter { !open.contains(resolved($0.path, hostId: $0.hostId)) }.prefix(recentCount)
        if !recents.isEmpty {
            MenuEntry.heading("Recent")
            for recent in recents {
                MenuEntry(recent.name, icon: recent.isRemote ? Icons.remoteProject : Icons.folder, note: recent.hostName) {
                    Task {
                        guard let opened = await appState.openRecent(recent, restoreSession: !isHome) else { return }
                        if isHome { appState.moveDraft(from: project, to: opened) }
                    }
                }
            }
        }
        MenuEntry.divider
        MenuEntry("Open another folder…", icon: Icons.projects) { Task { await appState.chooseProject() } }
        if !project.isRemote {
            MenuEntry("Reveal in Finder", icon: Icons.reveal) { NSWorkspace.shared.activateFileViewerSelecting([project.rootURL]) }
        }
        MenuEntry("Copy path", icon: Icons.copy) { appState.copyToPasteboard(project.root) }
    }

    private static func resolved(_ path: String, hostId: UUID?) -> String {
        RecentProject.key(path: hostId == nil ? URL(fileURLWithPath: path).resolvingSymlinksInPath().path : path, hostId: hostId)
    }

    /// As the sidebar has them, each worktree under its project.
    private static func ordered(_ appState: AppState) -> [ProjectState] {
        let hosts = [nil] + appState.projects.compactMap { $0.host?.id }.reduce(into: [UUID?]()) { if !$0.contains($1) { $0.append($1) } }
        return hosts.flatMap { appState.topLevelProjects(on: $0) }.flatMap { [$0] + appState.worktrees(of: $0) }
    }
}

extension AppState {
    /// What was typed on one project's home screen, taken to another's,
    /// unless something is waiting there. Attached files stay behind when
    /// the other project is on another machine.
    func moveDraft(from: ProjectState, to: ProjectState) {
        let text = pendingDraft[from.id] ?? "", files = pendingAttachments[from.id] ?? []
        guard from.id != to.id, (pendingDraft[to.id] ?? "").isEmpty, (pendingAttachments[to.id] ?? []).isEmpty else { return }
        if !text.isEmpty { pendingDraft[to.id] = text }
        pendingDraft[from.id] = nil
        if !files.isEmpty, from.host?.id == to.host?.id {
            pendingAttachments[to.id] = files
            pendingAttachments[from.id] = nil
        }
    }
}
