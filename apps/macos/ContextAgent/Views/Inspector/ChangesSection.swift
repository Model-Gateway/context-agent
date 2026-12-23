import SwiftUI

/// The selected project's uncommitted files, with Commit…; pushing, pulling
/// and merging a worktree are in the "…" menu.
struct ChangesSection: View {
    @Environment(AppState.self) private var appState
    var project: ProjectState

    @State private var pushSheet = false
    @State private var confirmMerge = false

    private var status: GitStatus? { project.gitStatus }
    private var fileCount: Int { project.dirtyCount }
    private var ahead: Int { status?.ahead ?? 0 }
    private var behind: Int { status?.behind ?? 0 }
    private var isPublished: Bool { status?.upstream != nil }
    /// Ahead of the upstream, or a branch with a remote but no upstream yet.
    private var canPush: Bool {
        guard let status, status.branch != nil, !(status.remotes ?? []).isEmpty else { return false }
        return !isPublished || ahead > 0
    }
    private var parent: ProjectState? { appState.parentProject(of: project) }
    private var parentBranch: String { parent?.branch ?? parent?.name ?? "parent" }
    /// A merge touches both checkouts and needs a clean worktree.
    private var canMerge: Bool { fileCount == 0 && !project.isRunning && !(parent?.isRunning ?? false) }
    private var busy: Bool { project.gitBusy != nil }

    var body: some View {
        InspectorSection {
            InspectorHeading(title: "Changes") {
                if let action = project.gitBusy {
                    BrailleSpinner(size: 11, tint: Theme.textSecondary)
                        .help(action)
                        .accessibilityLabel(action)
                }
                InspectorMenu(label: "Changes options") { menu }
            }
            if fileCount == 0 {
                InspectorNote("No changes" + onBranch)
            } else {
                summary
            }
            if let sync {
                InspectorNote(sync)
            }
            if let error = project.gitError {
                InspectorNote(error, tint: Theme.danger)
            }
        }
        .sheet(isPresented: $pushSheet) {
            PushSheet(project: project)
                .environment(appState)
        }
        .confirm("Merge “\(project.worktreeLabel)” into \(parentBranch)?", isPresented: $confirmMerge, message: "The branch is merged into \(parentBranch) with a merge commit; a conflict leaves \(parentBranch) untouched. “Merge and remove worktree” also deletes the checkout and the branch.", buttons: [
            DialogButton("Merge and remove worktree") { Task { await appState.mergeWorktree(project, deleteAfter: true) } },
            DialogButton("Merge") { Task { await appState.mergeWorktree(project, deleteAfter: false) } },
        ])
    }

    private var onBranch: String { project.branch.map { " on \($0)" } ?? "" }

    /// "4 files on main   +66 −5  [Commit…]"
    private var summary: some View {
        let lines = project.lineChanges
        let files = InspectorFormat.count(fileCount, "file")
        return HStack(spacing: 8) {
            // Too narrow for the branch: the count alone, not half a name.
            ViewThatFits(in: .horizontal) {
                Text(verbatim: files + onBranch)
                Text(verbatim: files)
            }
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
            .help(files + onBranch)
            Spacer(minLength: 0)
            LineCounts(added: lines.added, removed: lines.removed)
            Button("Commit…") {
                project.wantsCommitFocus = true
                appState.sidebarItem = .changes
            }
            .buttonStyle(AppButtonStyle(height: 26))
            .fixedSize()
            .disabled(busy)
            .help("Check the files and commit them on the Changes page")
        }
    }

    /// What the menu has to send or fetch: "2 commits to push, 1 to pull".
    private var sync: String? {
        if canPush, !isPublished { return "This branch isn’t on a remote yet" }
        switch (ahead > 0, behind > 0) {
        case (true, true): return "\(InspectorFormat.count(ahead, "commit")) to push, \(behind) to pull"
        case (true, false): return "\(InspectorFormat.count(ahead, "commit")) to push"
        case (false, true): return "\(InspectorFormat.count(behind, "commit")) to pull"
        case (false, false): return nil
        }
    }

    @MenuBuilder
    private var menu: [MenuEntry] {
        MenuEntry("Open Changes", icon: Icons.changes) { appState.sidebarItem = .changes }
        MenuEntry.divider
        MenuEntry(isPublished || !canPush ? "Push…" : "Publish branch…", icon: Icons.push, note: ahead > 0 ? "\(ahead)" : nil) { pushSheet = true }
            .disabled(busy || !canPush)
        MenuEntry("Pull", icon: Icons.pull, note: behind > 0 ? "\(behind)" : nil) {
            Task { await appState.pull(rebase: false, in: project) }
        }
        .disabled(busy || behind == 0)
        if project.isWorktree {
            MenuEntry("Merge into \(parentBranch)…", icon: Icons.merge, note: fileCount > 0 ? "Commit first" : nil) { confirmMerge = true }
                .disabled(busy || !canMerge)
        }
    }
}
