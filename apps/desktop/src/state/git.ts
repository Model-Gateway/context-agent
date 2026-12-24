// Port of apps/macos/ContextAgent/App/GitActions.swift: the Changes tab's git
// actions: include / leave out / discard, commit (box, per file, amend, undo),
// push / pull / fetch, branches, the log and commit message generation.
// Each action runs one backend `git/*` request under `project.gitBusy`,
// refreshes the status afterwards and reports failures as toasts; the views
// only decide when to ask for confirmation.
//
// `commitFromBox` is plugged into the store's mod+Return (`primaryAction`)
// through `extendApp` when this module loads.

import { BackendError, errorText } from '../backend/errors'
import { gitFileIsConflicted, gitShortHash, gitStagedFiles, type GitCommitResult, type GitDiscardResult, type GitFileStatus } from '../backend/types'
import { toasts, type ToastLevel } from '../components/toasts'
import { changeCardFile, changeCardId } from '../models/changeCard'
import { extendApp, useApp } from './app'
import { ChatState } from './chat'
import type { ProjectState } from './project'

/** `ToastCenter.show(_:kind:details:)`. */
function toast(message: string, level: ToastLevel, details?: string): void {
  toasts.push({ message, level, details })
}

// MARK: - The action runner

/// `gitAction(_:in:refreshLog:_:)`: runs one git action. Refuses while
/// another is in flight, shows `label` meanwhile (`project.gitBusy`),
/// refreshes the status afterwards (also on failure, since git may have done
/// part of the work) and toasts errors. Resolves with whether `body` succeeded.
export async function gitAction(label: string, project: ProjectState, body: () => Promise<void>, refreshLog = false): Promise<boolean> {
  const busy = project.gitBusy
  if (busy !== null) {
    toast(`Wait for “${busy}” to finish.`, 'info')
    return false
  }
  project.update((p) => (p.gitBusy = label))
  try {
    let ok = true
    try {
      await body()
    } catch (error) {
      ok = false
      const message = errorText(error)
      toast(`${label} failed: ${message}`, 'error', message)
    }
    await project.refreshGit()
    if (refreshLog) {
      await loadCommitLog(project)
      await loadBranches(project)
    }
    return ok
  } finally {
    project.update((p) => (p.gitBusy = null))
  }
}

// MARK: - The page

/// `ChangesView.load()`: call while a view that shows the diffs is mounted;
/// it loads the diffs and the branches and keeps the diffs fresh until the
/// returned function runs. Use it as an effect:
/// `useEffect(() => showChangesPage(project), [project])`. The log is the
/// view's to load, see `loadCommitLog`.
export function showChangesPage(project: ProjectState): () => void {
  // Before the status, which may be there already; `refreshGit` loads the diffs.
  project.update((p) => (p.changesVisible = true))
  if (project.selectedChangePath !== null && project.changeScroll === null) {
    useApp.getState().selectChange(project.selectedChangePath, project)
  }
  void (async () => {
    await useApp.getState().refreshGit(project)
    await loadBranches(project)
  })()
  return () => {
    project.changesVisible = false
  }
}

// MARK: - Index

/// `setIncluded(_:files:from:in:)`: ticks or unticks files. The ticks flip at
/// once (`pendingInclude`) and the git calls run one after another, so quick
/// clicks all count. `from` is the half whose tick was clicked: a quick
/// second click finds the file still in its old place.
export function setIncluded(included: boolean, files: readonly GitFileStatus[], project: ProjectState, from: boolean | null = null): void {
  const only = files.length === 1 ? files[0] : undefined
  if (files.length === 0) return
  const ids = files.map((file) => changeCardId(file.path, from ?? !included))
  project.update((p) => (p.pendingInclude = { ...p.pendingInclude, ...Object.fromEntries(ids.map((id) => [id, included])) }))
  const paths = files.flatMap((file) => gitPaths(file.path, !included, project))
  const previous = project.includeQueue
  project.includeQueue = (async () => {
    await previous
    while (project.gitBusy !== null) await new Promise((resolve) => setTimeout(resolve, 50))
    await gitAction(included ? 'Including files' : 'Leaving files out', project, async () => {
      if (included) await project.backend.gitStage(project.id, paths)
      else await project.backend.gitUnstage(project.id, paths)
    })
    project.update((p) => {
      p.pendingInclude = Object.fromEntries(Object.entries(p.pendingInclude).filter(([id]) => !ids.includes(id)))
      // The highlight follows the file to its other half.
      if (only && p.selectedChangePath === only.path) p.selectedChangeStaged = included
    })
  })()
}

/// `gitPaths(of:staged:in:)`: the paths git needs for a row: a staged rename
/// is two entries in the index, the new name and the old one.
function gitPaths(path: string, staged: boolean, project: ProjectState): string[] {
  const card = staged ? project.changeCards?.find((candidate) => candidate.id === changeCardId(path, staged)) : undefined
  const old = card ? changeCardFile(card)?.renamedFrom : null
  return old == null || old === path ? [path] : [path, old]
}

/// `discard(_:staged:in:)`: the views confirm first. Files left out go back
/// to what is ready to commit, or to the last commit; `staged` ones are left
/// out first, so they always go back to the last commit. New files are deleted.
export async function discardChanges(files: readonly GitFileStatus[], staged: boolean, project: ProjectState): Promise<void> {
  if (files.length === 0) return
  // Refused by the backend too, but only after the files were left out.
  if (project.isRunning) {
    toast('Wait for the running task to finish before discarding changes.', 'info')
    return
  }
  const paths = files.flatMap((file) => gitPaths(file.path, staged, project))
  let result: GitDiscardResult | null = null
  const ok = await gitAction('Discarding changes', project, async () => {
    if (staged) await project.backend.gitUnstage(project.id, paths)
    result = await project.backend.gitDiscard(project.id, paths)
  })
  const discarded = result as GitDiscardResult | null
  if (ok && discarded) {
    const parts: string[] = []
    if (discarded.restored > 0) parts.push(`restored ${discarded.restored} file${discarded.restored === 1 ? '' : 's'}`)
    if (discarded.deleted > 0) parts.push(`deleted ${discarded.deleted} new file${discarded.deleted === 1 ? '' : 's'}`)
    toast(parts.length === 0 ? 'Nothing to discard.' : `Discarded: ${parts.join(', ')}.`, 'success')
  }
}

// MARK: - Commits

/** The options of `commit(message:amend:all:paths:in:)`. */
export interface CommitOptions {
  /** `git commit --amend`. */
  amend?: boolean
  /** Stage everything first. */
  all?: boolean
  /** Commit only these files (staged first). */
  paths?: string[]
}

/// `commit(message:amend:all:paths:in:)`: one commit; `paths` commits only
/// those files (staged first), `all` stages everything first. Resolves with
/// the commit on success, null on failure (already toasted).
export async function commit(message: string, project: ProjectState, options: CommitOptions = {}): Promise<GitCommitResult | null> {
  const amend = options.amend ?? false
  const all = options.all ?? false
  const paths = options.paths ?? []
  let result: GitCommitResult | null = null
  const ok = await gitAction(
    amend ? 'Amending' : 'Committing',
    project,
    async () => {
      result = await project.backend.gitCommit(project.id, message, amend, all, paths)
    },
    true,
  )
  const committed = result as GitCommitResult | null
  if (!ok || !committed) return null
  toast(`${amend ? 'Amended' : 'Committed'} ${gitShortHash(committed)} · ${ChatState.clip(committed.subject, 60)}`, 'success')
  return committed
}

/// `commitFromBox(in:amend:all:)`: the commit box (button, mod+Return): the
/// ticked files, or every file when none is ticked, as the button says.
/// `amend` adds the ticked files to the last commit and keeps its message
/// when the box is empty.
export async function commitFromBox(project: ProjectState, options: { amend?: boolean; all?: boolean } = {}): Promise<void> {
  const amend = options.amend ?? false
  const all = options.all ?? false
  await project.includeQueue
  const message = project.commitMessage.trim()
  if (message.length === 0 && !amend) {
    toast('Describe your changes first.', 'info')
    return
  }
  const status = project.gitStatus
  if (!amend && (status?.files.length ?? 0) === 0) {
    toast('There is nothing to commit.', 'info')
    return
  }
  const nothingTicked = status === null || gitStagedFiles(status).length === 0
  if ((all || nothingTicked) && !amend && status?.files.some(gitFileIsConflicted)) {
    toast('Fix the merge conflicts and tick those files first.', 'warning')
    return
  }
  if ((await commit(message, project, { amend, all: all || (nothingTicked && !amend) })) !== null) {
    project.update((p) => (p.commitMessage = ''))
  }
}

/// `undoLastCommit(in:)`: `git reset --soft HEAD~1`; the undone subject
/// becomes the draft when the box is empty.
export async function undoLastCommit(project: ProjectState): Promise<void> {
  let undone: GitCommitResult | null = null
  const ok = await gitAction(
    'Undoing last commit',
    project,
    async () => {
      undone = await project.backend.gitUndoCommit(project.id)
    },
    true,
  )
  const result = undone as GitCommitResult | null
  if (!ok || !result) return
  if (project.commitMessage.trim().length === 0) {
    project.update((p) => (p.commitMessage = result.subject))
  }
  toast(`Undid ${gitShortHash(result)}; its files are ready to commit again.`, 'success')
}

/// `generateCommitMessage(in:)`: fills the commit box from the staged
/// changes (or everything when nothing is staged) through the project's
/// model; mock mode and a failed model call produce a heuristic message and
/// say so. Resolves with the message, null when nothing was generated.
export async function generateCommitMessage(project: ProjectState): Promise<string | null> {
  if (project.generatingMessage) return null
  project.update((p) => (p.generatingMessage = true))
  try {
    const generated = await project.backend.gitCommitMessage(project.id)
    project.update((p) => (p.commitMessage = generated.message))
    if (generated.error != null) {
      toast('The model could not write the message; using a summary of the files instead.', 'warning', generated.error)
    } else if (generated.source === 'heuristic') {
      toast('Mock mode: message summarized from the file list.', 'info')
    }
    return generated.message
  } catch (error) {
    const message = errorText(error)
    toast(`Could not generate a commit message: ${message}`, 'error', message)
    return null
  } finally {
    project.update((p) => (p.generatingMessage = false))
  }
}

// MARK: - Remote

/** The options of `push(remote:branch:setUpstream:force:in:)`. */
export interface PushOptions {
  remote: string | null
  branch: string | null
  setUpstream: boolean
  force: boolean
}

/// `push(remote:branch:setUpstream:force:in:)`: rejects (instead of
/// toasting) so the push sheet can show git's output inline; resolves with
/// git's output.
export async function push(project: ProjectState, options: PushOptions): Promise<string> {
  const busy = project.gitBusy
  if (busy !== null) throw BackendError.rpc(-1, `wait for “${busy}” to finish`)
  project.update((p) => (p.gitBusy = options.force ? 'Force pushing' : 'Pushing'))
  try {
    try {
      const output = await project.backend.gitPush(project.id, options.remote, options.branch, options.setUpstream, options.force)
      await project.refreshGit()
      await loadBranches(project)
      await loadCommitLog(project)
      return output.output
    } catch (error) {
      await project.refreshGit()
      throw error
    }
  } finally {
    project.update((p) => (p.gitBusy = null))
  }
}

/** `pull(rebase:in:)`: resolves with whether it worked (a failure is already toasted). */
export async function pull(rebase: boolean, project: ProjectState): Promise<boolean> {
  let output = ''
  const ok = await gitAction(
    rebase ? 'Pulling (rebase)' : 'Pulling',
    project,
    async () => {
      output = (await project.backend.gitPull(project.id, rebase)).output
    },
    true,
  )
  if (ok) {
    const source = project.gitStatus?.upstream ?? 'the remote'
    const unchanged = output.includes('Already up to date')
    toast(unchanged ? `Already up to date with ${source}.` : `Pulled from ${source}.`, 'success', unchanged || output.length === 0 ? undefined : output)
  }
  return ok
}

/** `refreshChanges(in:)`: "Refresh": what the remotes have now, then the files, diffs, log and branches. */
export async function refreshChanges(project: ProjectState): Promise<void> {
  const hasRemote = (project.gitStatus?.remotes ?? []).length > 0
  await gitAction(
    'Checking for updates',
    project,
    async () => {
      if (hasRemote) await project.backend.gitFetch(project.id)
    },
    true,
  )
}

// MARK: - Branches and log

/** `loadBranches(_:)`: `git/branches` into `project.branches`; failures are ignored. */
export async function loadBranches(project: ProjectState): Promise<void> {
  if (!project.isGitRepository) return
  try {
    const branches = await project.backend.gitBranches(project.id)
    project.update((p) => (p.branches = branches))
  } catch {
    // `try?` in Swift: the menu keeps what it had.
  }
}

/** `checkout(_:create:in:)`: `git switch [-c]`; refused by the backend while a task runs. */
export async function checkout(branch: string, create: boolean, project: ProjectState): Promise<void> {
  const name = branch.trim()
  if (name.length === 0) return
  let now: string | null = null
  const ok = await gitAction(
    create ? 'Creating branch' : 'Switching branch',
    project,
    async () => {
      now = await project.backend.gitCheckout(project.id, name, create)
    },
    true,
  )
  if (ok) {
    const current = (now as string | null) ?? name
    toast(create ? `Created and switched to ${current}.` : `Switched to ${current}.`, 'success')
    await project.refreshStatus()
  }
}

/// `loadCommitLog(_:)`: the last 20 commits, and those the upstream branch
/// lacks (`git/log`); failures are ignored. The Changes page calls it again
/// whenever `branch`, `head`, `upstream` or `ahead` of the status changes.
export async function loadCommitLog(project: ProjectState): Promise<void> {
  if (!project.isGitRepository) return
  try {
    const log = await project.backend.gitLog(project.id, 20)
    project.update((p) => (p.commitLog = log))
  } catch {
    // `try?` in Swift: the list keeps what it had.
  }
  const ahead = project.gitStatus?.ahead ?? 0
  try {
    const unpushed = ahead === 0 ? [] : await project.backend.gitLog(project.id, Math.min(ahead, 200), true)
    project.update((p) => (p.unpushedCommits = unpushed))
  } catch {
    // As above.
  }
}

// MARK: - Store wiring

extendApp({ commitFromBox: (project) => commitFromBox(project) })
