// Port of `FileSearch` (apps/macos/ContextAgent/Views/Editor/SearchPane.swift):
// find in files for the editor's Search pane. One per `EditorWorkspace`
// (`workspace.search`), so switching panes loses neither the query nor what
// was found. Like the documents, it is mutated in place and tells its
// subscribers through `changed()`; `useFileSearch` subscribes a view.
// Opening a match is `openSearchMatch` / `openFirstSearchMatch` (state/editor.ts).

import { useCallback, useSyncExternalStore } from 'react'
import { errorText } from '../backend/errors'
import type { FileMatch } from '../backend/types'
import type { ProjectState } from './project'

/** The matches of one file (`FileSearch.Group`). */
export interface FileSearchGroup {
  path: string
  matches: FileMatch[]
}

/** Queries shorter than this are not searched. */
export const FILE_SEARCH_MINIMUM_LENGTH = 2

const SEARCH_DELAY_MS = 150

export class FileSearch {
  query = ''
  groups: readonly FileSearchGroup[] = []
  /** The query `groups` answers. */
  answered = ''
  truncated = false
  searching = false
  error: string | null = null
  /** Files whose matches are folded away. Replaced, never mutated in place. */
  collapsed: ReadonlySet<string> = new Set()
  /** The match opened last. */
  opened: FileMatch | null = null
  /** Bumped to put the cursor in the field (mod+shift+F). */
  focusRequest = 0

  /** Bumped by every `changed()`. */
  version = 0
  private readonly listeners = new Set<() => void>()
  private timer: ReturnType<typeof setTimeout> | null = null
  /** Bumped by every `run`: an answer to an older one is dropped. */
  private generation = 0

  get trimmedQuery(): string {
    return this.query.trim()
  }

  get matchCount(): number {
    return this.groups.reduce((sum, group) => sum + group.matches.length, 0)
  }

  /** The line under the field: "12 results in 3 files", "No results", the error; null before an answer. */
  get summary(): string | null {
    if (this.error !== null) return `The search failed: ${this.error}`
    if (this.answered.length === 0) return null
    if (this.groups.length === 0) return 'No results'
    const count = this.matchCount
    const files = this.groups.length
    return `${this.truncated ? 'First ' : ''}${count} result${count === 1 ? '' : 's'} in ${files} file${files === 1 ? '' : 's'}`
  }

  /** What the field holds; searches shortly after the last keystroke. */
  setQuery(query: string, project: ProjectState): void {
    if (query === this.query) return
    this.query = query
    this.run(project)
  }

  /// Searches `delay` ms after the last call; the previous results stay up
  /// until the answer, so the list does not blink.
  run(project: ProjectState, delay = SEARCH_DELAY_MS): void {
    this.cancel()
    const query = this.trimmedQuery
    if ([...query].length < FILE_SEARCH_MINIMUM_LENGTH) {
      this.searching = false
      this.groups = []
      this.answered = ''
      this.truncated = false
      this.error = null
      this.changed()
      return
    }
    this.searching = true
    this.changed()
    const generation = this.generation
    this.timer = setTimeout(() => {
      this.timer = null
      void this.search(query, project, generation)
    }, delay)
  }

  /** Searches again for what the pane shows (files were saved, or the agent edited them). */
  refresh(project: ProjectState): void {
    if (this.answered.length > 0) this.run(project, 0)
  }

  /** Puts the cursor in the field, starting from `seed` when there is one. */
  requestFocus(project: ProjectState, seed: string | null = null): void {
    if (seed !== null) this.query = seed
    this.focusRequest += 1
    this.run(project)
  }

  toggleCollapsed(path: string): void {
    const collapsed = new Set(this.collapsed)
    if (!collapsed.delete(path)) collapsed.add(path)
    this.collapsed = collapsed
    this.changed()
  }

  setOpened(match: FileMatch): void {
    this.opened = match
    this.changed()
  }

  /** Drops the search under way (its answer is ignored). */
  cancel(): void {
    this.generation += 1
    if (this.timer !== null) clearTimeout(this.timer)
    this.timer = null
  }

  subscribe(listener: () => void): () => void {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  private async search(query: string, project: ProjectState, generation: number): Promise<void> {
    let groups: FileSearchGroup[] = []
    let truncated = false
    let failure: string | null = null
    try {
      const found = await project.backend.filesGrep(project.id, query, { limit: 500, perFile: 100 })
      groups = groupMatches(found.matches)
      truncated = found.truncated
    } catch (error) {
      failure = errorText(error)
    }
    if (generation !== this.generation) return
    this.groups = groups
    this.truncated = truncated
    this.error = failure
    if (query !== this.answered) this.collapsed = new Set()
    this.answered = query
    this.searching = false
    this.changed()
  }

  private changed(): void {
    this.version += 1
    for (const listener of [...this.listeners]) listener()
  }
}

/** `FileSearch.grouped(_:)`: by file, in the order they were found. */
export function groupMatches(matches: readonly FileMatch[]): FileSearchGroup[] {
  const groups = new Map<string, FileSearchGroup>()
  for (const match of matches) {
    const existing = groups.get(match.path)
    if (existing) existing.matches.push(match)
    else groups.set(match.path, { path: match.path, matches: [match] })
  }
  return [...groups.values()]
}

/** Characters shown before the match in a result row. */
const MATCH_LEAD = 12

/// `SearchMatchRow.line`: the row's text in three parts, the match set off
/// and little enough before it to stay in a narrow pane ("…" marks a cut).
export function searchMatchParts(match: FileMatch): { before: string; found: string; after: string } {
  const text = match.text
  const start = Math.min(Math.max(0, match.highlight_start), text.length)
  const end = Math.min(Math.max(start, match.highlight_end), text.length)
  let from = start > MATCH_LEAD + 6 ? start - MATCH_LEAD : 0
  // Not in the middle of a surrogate pair.
  if (from > 0 && /[\uDC00-\uDFFF]/.test(text.charAt(from))) from -= 1
  return { before: (from > 0 ? '…' : '') + text.slice(from, start), found: text.slice(start, end), after: text.slice(end) }
}

/** Re-renders whenever the search changes; returns its version (-1 for none). */
export function useFileSearch(search: FileSearch | null): number {
  const subscribe = useCallback((listener: () => void) => (search ? search.subscribe(listener) : () => undefined), [search])
  return useSyncExternalStore(subscribe, () => (search ? search.version : -1))
}
