// Port of apps/macos/ContextAgent/Views/Editor/ChangeTracker.swift: keeps
// the list of lines that differ from the last commit for one open file,
// while it is edited. The backend has no call for a file's committed text,
// but `git/diff` says how the file on disk got away from it, so that is
// undone on what `file/read` returns (`readCommittedFile`). It works the
// same for a project on another machine.
//
// No marks: outside a git repository or before its first commit, for a file
// the last commit does not have (untracked, ignored, just added; as in VS
// Code), in a merge conflict, and above `CHANGE_TRACKER_MAX_BYTES`.

import type { BackendClient } from '../backend/client'
import { lineChangesEqual, TextLines, undoDiffs, type CommittedFile, type CommittedText, type LineChange } from '../models/lineDiff'
import { utf8Length } from '../models/transcript'
import type { EditorDocument } from './editor'
import type { ProjectState } from './project'

/** `ChangeTracker.maxBytes`: above this the file is left alone; `file/read` opens less than that for editing. */
export const CHANGE_TRACKER_MAX_BYTES = 1_000_000

const COMPARE_DELAY_MS = 120
const RETRY_DELAY_MS = 700

/// What the committed text was fetched for: another commit, another state in
/// git or other contents on disk ask for a new look.
interface Source {
  head: string
  status: string | null
  hash: string | null
}

/** `ChangeTracker`: one per mounted text view; call `dispose()` when it goes. */
export class ChangeTracker {
  changes: readonly LineChange[] = []
  committed: CommittedText | null = null
  /** `changes` describe an older text. */
  isStale = false

  private source: Source | null = null
  private notInCommit = false
  /** The newest fetch; an older one drops its answer. */
  private fetching = 0
  private comparison: ReturnType<typeof setTimeout> | null = null

  constructor(
    private readonly document: EditorDocument,
    /** Called whenever `changes` were replaced. */
    private readonly onChange: () => void,
  ) {}

  dispose(): void {
    this.fetching += 1
    this.stopComparison()
  }

  // MARK: The committed text

  /** `follow(_:)`: call on every change of the project's git status or the document: fetches when there is a reason to. */
  follow(project: ProjectState): void {
    const document = this.document
    const head = project.gitStatus?.head
    if (!project.isGitRepository || head == null || document.truncated || document.loading) {
      this.source = null
      this.forget()
      return
    }
    const status = project.gitStatus?.files.find((file) => file.path === document.path)?.status ?? null
    const known = this.source
    if (known && known.head === head && known.status === status && known.hash === document.hash) return
    const sameCommit = known?.head === head
    this.source = { head, status, hash: document.hash }
    if (!sameCommit) this.notInCommit = false
    // Untracked, added, renamed or copied: the commit has no file of this name.
    if (this.notInCommit || /[?ARC]/.test(status ?? '')) {
      this.forget()
      return
    }
    void this.fetch(project, sameCommit)
  }

  private async fetch(project: ProjectState, sameCommit: boolean): Promise<void> {
    this.fetching += 1
    const fetching = this.fetching
    // The file can change between the calls; what they say then does not fit together.
    for (let attempt = 0; attempt < 3; attempt += 1) {
      if (attempt > 0) await new Promise((resolve) => setTimeout(resolve, RETRY_DELAY_MS))
      if (fetching !== this.fetching) return
      const file = await readCommittedFile(this.document.path, project.id, project.backend)
      if (fetching !== this.fetching) return
      if (file.kind === 'unknown') continue
      // Git reports no change for an ignored file either: then the
      // "committed" text is another one after each save.
      if (file.kind === 'absent' || (sameCommit && !file.isChanged && this.committed !== null && this.committed.text !== file.committed.text)) {
        this.notInCommit = true
        this.forget()
      } else {
        this.committed = file.committed
        this.textChanged({ wait: false })
      }
      return
    }
    this.forget()
  }

  private forget(): void {
    this.fetching += 1
    this.stopComparison()
    this.committed = null
    this.isStale = false
    if (this.changes.length === 0) return
    this.changes = []
    this.onChange()
  }

  // MARK: The edited text

  /// `textChanged(wait:line:inserted:)`: compares again, a moment after the
  /// last keystroke. Until then the marks below the edit move along with
  /// their lines: `line` (from 0) is where the edit began, `inserted` how
  /// many lines it added.
  textChanged({ wait = true, line = 0, inserted = 0 }: { wait?: boolean; line?: number; inserted?: number } = {}): void {
    this.stopComparison()
    if (this.committed === null) return
    if (utf8Length(this.document.text) > CHANGE_TRACKER_MAX_BYTES) {
      this.changes = []
      this.onChange()
      return
    }
    this.isStale = true
    if (inserted !== 0) {
      this.changes = this.changes.map((change) => moveLineChange(change, inserted, line))
      this.onChange()
    }
    this.comparison = setTimeout(() => this.compareNow(), wait ? COMPARE_DELAY_MS : 0)
  }

  /** `compareNow()`: the marks as of now, for a click that comes before the comparison. */
  compareNow(): void {
    if (!this.isStale || this.committed === null) return
    this.stopComparison()
    this.isStale = false
    const changes = this.committed.changes(new TextLines(this.document.text))
    if (lineChangesEqual(changes, this.changes)) return
    this.changes = changes
    this.onChange()
  }

  private stopComparison(): void {
    if (this.comparison !== null) clearTimeout(this.comparison)
    this.comparison = null
  }
}

/** `ChangeTracker.move`: a mark after `delta` lines went in at `line`. */
export function moveLineChange(change: LineChange, delta: number, line: number): LineChange {
  const { start, end } = change.lines
  if (start > line) {
    const moved = Math.max(line, start + delta)
    return { ...change, lines: { start: moved, end: moved + end - start } }
  }
  if (line < end) return { ...change, lines: { start, end: Math.max(start + 1, end + delta) } }
  return change
}

/** `CommittedFile.read`. */
export async function readCommittedFile(path: string, projectId: string, backend: BackendClient): Promise<CommittedFile> {
  // Taken literally, or `[id].tsx` would match other files as well.
  const literal = ':(literal)' + path
  try {
    const before = await backend.fileRead(projectId, path, CHANGE_TRACKER_MAX_BYTES)
    if (before.truncated) return { kind: 'unknown' }
    const [working, staged] = await Promise.all([backend.gitDiff(projectId, literal, false), backend.gitDiff(projectId, literal, true)])
    if (working.truncated || staged.truncated) return { kind: 'unknown' }
    // An agent at work may have written it since: not every difference
    // shows in the lines the diffs quote.
    const file = await backend.fileRead(projectId, path, CHANGE_TRACKER_MAX_BYTES)
    if (file.hash !== before.hash) return { kind: 'unknown' }
    return undoDiffs([working.diff, staged.diff], file.content)
  } catch {
    return { kind: 'unknown' }
  }
}
