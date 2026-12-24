// Port of apps/macos/ContextAgent/Models/ChangeCard.swift: the cards of the
// Changes page. Loading them is `ProjectState.loadChangeCards`.

import type { DiffFile } from './parsedDiff'

/** `ChangeCard.Content`. */
export type ChangeCardContent =
  | { kind: 'diff'; file: DiffFile }
  /** Nothing to draw; says why ("Binary file."). */
  | { kind: 'note'; text: string }
  /** Left out of the bulk load; "Show changes" fetches it. */
  | { kind: 'notLoaded' }

/// `ChangeCard`: one card of the Changes page: a changed file with its diff.
/// A file that is partly ready to commit has two, one per half.
export interface ChangeCard {
  /** `changeCardId(path, staged)`. */
  id: string
  path: string
  /** Ready to commit (the index), as opposed to the working tree. */
  staged: boolean
  /** The status letter of this half (`gitFileHalfCode`). */
  code: string
  content: ChangeCardContent
}

/** `ChangeScrollRequest`: scroll the diffs to a file; `token` makes a repeated click count. */
export interface ChangeScrollRequest {
  path: string
  staged: boolean
  token: number
}

/** `ChangeCard.id(path:staged:)`. */
export function changeCardId(path: string, staged: boolean): string {
  return (staged ? 'ready|' : 'left|') + path
}

export function makeChangeCard(path: string, staged: boolean, code: string, content: ChangeCardContent): ChangeCard {
  return { id: changeCardId(path, staged), path, staged, code, content }
}

/** `ChangeCard.file`: the diff, when the card has one. */
export function changeCardFile(card: ChangeCard): DiffFile | null {
  return card.content.kind === 'diff' ? card.content.file : null
}

/** `ChangeCard.untrackedLimit` / `singleDiffLimit`: how many untracked files are read, and single diffs fetched, per load. */
export const CHANGE_CARD_UNTRACKED_LIMIT = 60
export const CHANGE_CARD_SINGLE_DIFF_LIMIT = 40
/** `ChangeCard.untrackedMaxBytes`. */
export const CHANGE_CARD_UNTRACKED_MAX_BYTES = 200_000
