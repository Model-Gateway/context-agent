import SwiftUI
import AppKit

// The Changes tab's git actions: include / leave out / discard, commit (box,
// per file, amend, undo), push / pull / fetch, branches, the log and commit
// message generation. Each action runs one backend `git/*` request under
// `project.gitBusy`, refreshes the status afterwards and reports failures
// as toasts; the views only decide when to ask for confirmation.

extension AppState {
    /// Runs one git action: refuses while another is in flight, shows the
    /// label meanwhile, refreshes the status afterwards (also on failure,
    /// since git may have done part of the work) and toasts errors.
    /// Returns whether `body` succeeded.
    @discardableResult
    private func gitAction(_ label: String, in project: ProjectState, refreshLog: Bool = false, _ body: () async throws -> Void) async -> Bool {
        if let busy = project.gitBusy {
            toasts.show("Wait for “\(busy)” to finish.", kind: .info)
            return false
        }
        project.gitBusy = label
        defer { project.gitBusy = nil }
        var ok = true
        do {
            try await body()
        } catch {
            ok = false
            toasts.show("\(label) failed: \(error.localizedDescription)", kind: .error, details: error.localizedDescription)
        }
        await project.refreshGit()
        if refreshLog {
            await loadCommitLog(project)
            await loadBranches(project)
        }
        return ok
    }

    // MARK: Index

    /// Ticks or unticks files. The ticks flip at once (`pendingInclude`) and
    /// the git calls run one after another, so quick clicks all count.
    /// `from` is the half whose tick was clicked: a quick second click finds
    /// the file still in its old place.
    func setIncluded(_ included: Bool, files: [GitFileStatus], from half: Bool? = nil, in project: ProjectState) {
        guard !files.isEmpty else { return }
        let ids = files.map { ChangeCard.id(path: $0.path, staged: half ?? !included) }
        for id in ids { project.pendingInclude[id] = included }
        let paths = files.flatMap { gitPaths(of: $0.path, staged: !included, in: project) }
        let previous = project.includeQueue
        project.includeQueue = Task {
            await previous?.value
            while project.gitBusy != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            await gitAction(included ? "Including files" : "Leaving files out", in: project) {
                if included {
                    try await project.backend.gitStage(projectId: project.id, paths: paths)
                } else {
                    try await project.backend.gitUnstage(projectId: project.id, paths: paths)
                }
            }
            for id in ids { project.pendingInclude[id] = nil }
            // The highlight follows the file to its other half.
            if files.count == 1, project.selectedChangePath == files[0].path { project.selectedChangeStaged = included }
        }
    }

    /// The path git needs for a row: a staged rename is two entries in the
    /// index, the new name and the old one.
    private func gitPaths(of path: String, staged: Bool, in project: ProjectState) -> [String] {
        let id = ChangeCard.id(path: path, staged: staged)
        guard staged, let old = project.changeCards?.first(where: { $0.id == id })?.file?.renamedFrom, old != path else { return [path] }
        return [path, old]
    }

    /// The views confirm first. Files left out go back to what is ready to
    /// commit, or to the last commit; `staged` ones are left out first, so
    /// they always go back to the last commit. New files are deleted.
    func discard(_ files: [GitFileStatus], staged: Bool, in project: ProjectState) async {
        guard !files.isEmpty else { return }
        // Refused by the backend too, but only after the files were left out.
        guard !project.isRunning else {
            toasts.show("Wait for the running task to finish before discarding changes.", kind: .info)
            return
        }
        let paths = files.flatMap { gitPaths(of: $0.path, staged: staged, in: project) }
        var result: GitDiscardResult?
        let ok = await gitAction("Discarding changes", in: project) {
            if staged { try await project.backend.gitUnstage(projectId: project.id, paths: paths) }
            result = try await project.backend.gitDiscard(projectId: project.id, paths: paths)
        }
        if ok, let result {
            var parts: [String] = []
            if result.restored > 0 { parts.append("restored \(result.restored) file\(result.restored == 1 ? "" : "s")") }
            if result.deleted > 0 { parts.append("deleted \(result.deleted) new file\(result.deleted == 1 ? "" : "s")") }
            toasts.show(parts.isEmpty ? "Nothing to discard." : "Discarded: " + parts.joined(separator: ", ") + ".", kind: .success)
        }
    }

    // MARK: Commits

    /// One commit; `paths` commits only those files (staged first), `all`
    /// stages everything first. Returns the commit on success.
    @discardableResult
    func commit(message: String, amend: Bool = false, all: Bool = false, paths: [String] = [], in project: ProjectState) async -> GitCommitResult? {
        var result: GitCommitResult?
        let ok = await gitAction(amend ? "Amending" : "Committing", in: project, refreshLog: true) {
            result = try await project.backend.gitCommit(projectId: project.id, message: message, amend: amend, all: all, paths: paths)
        }
        guard ok, let result else { return nil }
        toasts.show("\(amend ? "Amended" : "Committed") \(result.shortHash) · \(ChatState.clip(result.subject, 60))", kind: .success)
        return result
    }

    /// The commit box (button, ⌘⏎): the ticked files, or every file when
    /// none is ticked, as the button says. `amend` adds the ticked files to
    /// the last commit and keeps its message when the box is empty.
    func commitFromBox(in project: ProjectState, amend: Bool = false, all: Bool = false) async {
        await project.includeQueue?.value
        let message = project.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || amend else {
            toasts.show("Describe your changes first.", kind: .info)
            return
        }
        let status = project.gitStatus
        guard amend || !(status?.files.isEmpty ?? true) else {
            toasts.show("There is nothing to commit.", kind: .info)
            return
        }
        let nothingTicked = status?.stagedFiles.isEmpty ?? true
        if (all || nothingTicked), !amend, status?.files.contains(where: \.isConflicted) ?? false {
            toasts.show("Fix the merge conflicts and tick those files first.", kind: .warning)
            return
        }
        if await commit(message: message, amend: amend, all: all || (nothingTicked && !amend), in: project) != nil {
            project.commitMessage = ""
        }
    }

    /// `git reset --soft HEAD~1`; the undone subject becomes the draft when the box is empty.
    func undoLastCommit(in project: ProjectState) async {
        var undone: GitCommitResult?
        let ok = await gitAction("Undoing last commit", in: project, refreshLog: true) {
            undone = try await project.backend.gitUndoCommit(projectId: project.id)
        }
        guard ok, let undone else { return }
        if project.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            project.commitMessage = undone.subject
        }
        toasts.show("Undid \(undone.shortHash); its files are ready to commit again.", kind: .success)
    }

    /// Fills the commit box from the staged changes (or everything when
    /// nothing is staged) through the project's model; mock mode and a
    /// failed model call produce a heuristic message and say so.
    @discardableResult
    func generateCommitMessage(in project: ProjectState) async -> String? {
        guard !project.generatingMessage else { return nil }
        project.generatingMessage = true
        defer { project.generatingMessage = false }
        do {
            let generated = try await project.backend.gitCommitMessage(projectId: project.id)
            project.commitMessage = generated.message
            if let error = generated.error {
                toasts.show("The model could not write the message; using a summary of the files instead.", kind: .warning, details: error)
            } else if generated.source == "heuristic" {
                toasts.show("Mock mode: message summarized from the file list.", kind: .info)
            }
            return generated.message
        } catch {
            toasts.show("Could not generate a commit message: \(error.localizedDescription)", kind: .error, details: error.localizedDescription)
            return nil
        }
    }

    // MARK: Remote

    /// Throws so the push sheet can show git's output inline.
    func push(remote: String?, branch: String?, setUpstream: Bool, force: Bool, in project: ProjectState) async throws -> String {
        if let busy = project.gitBusy {
            throw BackendError.rpc(code: -1, message: "wait for “\(busy)” to finish", kind: nil)
        }
        project.gitBusy = force ? "Force pushing" : "Pushing"
        defer { project.gitBusy = nil }
        do {
            let output = try await project.backend.gitPush(projectId: project.id, remote: remote, branch: branch, setUpstream: setUpstream, force: force)
            await project.refreshGit()
            await loadBranches(project)
            await loadCommitLog(project)
            return output.output
        } catch {
            await project.refreshGit()
            throw error
        }
    }

    @discardableResult
    func pull(rebase: Bool, in project: ProjectState) async -> Bool {
        var output = ""
        let ok = await gitAction(rebase ? "Pulling (rebase)" : "Pulling", in: project, refreshLog: true) {
            output = try await project.backend.gitPull(projectId: project.id, rebase: rebase).output
        }
        if ok {
            let source = project.gitStatus?.upstream ?? "the remote"
            let unchanged = output.contains("Already up to date")
            toasts.show(unchanged ? "Already up to date with \(source)." : "Pulled from \(source).", kind: .success, details: unchanged || output.isEmpty ? nil : output)
        }
        return ok
    }

    /// "Refresh": what the remotes have now, then the files, diffs, log and branches.
    func refreshChanges(in project: ProjectState) async {
        let hasRemote = !(project.gitStatus?.remotes ?? []).isEmpty
        await gitAction("Checking for updates", in: project, refreshLog: true) {
            if hasRemote { _ = try await project.backend.gitFetch(projectId: project.id) }
        }
    }

    // MARK: Branches and log

    func loadBranches(_ project: ProjectState) async {
        guard project.isGitRepository else { return }
        if let branches = try? await project.backend.gitBranches(projectId: project.id) {
            project.branches = branches
        }
    }

    /// `git switch [-c]`; refused by the backend while a task runs.
    func checkout(_ branch: String, create: Bool, in project: ProjectState) async {
        let name = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var now: String?
        let ok = await gitAction(create ? "Creating branch" : "Switching branch", in: project, refreshLog: true) {
            now = try await project.backend.gitCheckout(projectId: project.id, branch: name, create: create)
        }
        if ok {
            toasts.show(create ? "Created and switched to \(now ?? name)." : "Switched to \(now ?? name).", kind: .success)
            await project.refreshStatus()
        }
    }

    func loadCommitLog(_ project: ProjectState) async {
        guard project.isGitRepository else { return }
        if let log = try? await project.backend.gitLog(projectId: project.id, limit: 20) {
            project.commitLog = log
        }
        let ahead = project.gitStatus?.ahead ?? 0
        if ahead == 0 {
            project.unpushedCommits = []
        } else if let log = try? await project.backend.gitLog(projectId: project.id, limit: min(ahead, 200), unpushed: true) {
            project.unpushedCommits = log
        }
    }
}
