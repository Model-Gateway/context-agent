import type { ChangeCard } from '../../models/changeCard'
import { diffFileLineCount, diffHunkLabel, type DiffFile, type DiffLineKind } from '../../models/parsedDiff'

// `DiffPageDocument` (DiffPage.swift): what each card of the page shows.

/** Longer files start folded; so does everything past the page's total. */
const FILE_LINE_LIMIT = 600
const PAGE_LINE_LIMIT = 6000
/** A minified line would otherwise wrap over many screens. */
const LINE_LENGTH_LIMIT = 2000

export interface DiffRow {
  kind: DiffLineKind | 'hunk'
  text: string
  oldNumber: number | null
  newNumber: number | null
}

export type CardBody =
  | { kind: 'collapsed' }
  | { kind: 'note'; text: string }
  /** Loads or unfolds the card. */
  | { kind: 'show'; text: string }
  | { kind: 'lines'; file: DiffFile }

/** `shown` cards were unfolded by hand past the size limits. */
export function diffPageBodies(cards: readonly ChangeCard[], collapsed: ReadonlySet<string>, shown: ReadonlySet<string>): { bodies: CardBody[]; maxNumber: number } {
  let budget = PAGE_LINE_LIMIT
  let maxNumber = 0
  const bodies = cards.map((card): CardBody => {
    if (collapsed.has(card.id)) return { kind: 'collapsed' }
    if (card.content.kind === 'note') return { kind: 'note', text: card.content.text }
    if (card.content.kind === 'notLoaded') return { kind: 'show', text: 'Show changes' }
    const { file } = card.content
    if (file.hunks.length === 0) return { kind: 'note', text: emptyNote(file) }
    const count = diffFileLineCount(file)
    if (!shown.has(card.id) && (count > FILE_LINE_LIMIT || count > budget)) return { kind: 'show', text: `Show ${count.toLocaleString('en-US')} lines` }
    budget -= count
    for (const hunk of file.hunks) {
      for (const line of hunk.lines) maxNumber = Math.max(maxNumber, line.oldNumber ?? 0, line.newNumber ?? 0)
    }
    return { kind: 'lines', file }
  })
  return { bodies, maxNumber }
}

function emptyNote(file: DiffFile): string {
  if (file.isBinary) return 'Binary file.'
  if (file.renamedFrom !== null) return `Renamed from ${file.renamedFrom}, with no other changes.`
  return file.isNew ? 'Empty file.' : 'No text changes.'
}

export function diffRows(file: DiffFile, path: string): DiffRow[] {
  return file.hunks.flatMap((hunk) => [
    { kind: 'hunk' as const, text: diffHunkLabel(hunk, path), oldNumber: null, newNumber: null },
    ...hunk.lines.map(({ kind, displayText, oldNumber, newNumber }) => ({ kind, text: lineText(displayText), oldNumber, newNumber })),
  ])
}

function lineText(text: string): string {
  const cut = text.length > LINE_LENGTH_LIMIT ? `${text.slice(0, LINE_LENGTH_LIMIT)} …` : text
  // A stray line separator would start a row of its own.
  return cut.replace(/[\n\r\v\f\u0085\u2028\u2029]/g, ' ')
}

/** Every refresh parses the diffs again: a card that says the same keeps its object, and its lines are not drawn again. */
export function keepEqualCards(old: readonly ChangeCard[], next: readonly ChangeCard[]): ChangeCard[] {
  const byId = new Map(old.map((card) => [card.id, card]))
  return next.map((card) => {
    const before = byId.get(card.id)
    return before && isSameCard(before, card) ? before : card
  })
}

function isSameCard(a: ChangeCard, b: ChangeCard): boolean {
  if (a === b) return true
  if (a.code !== b.code) return false
  if (a.content.kind === 'note') return b.content.kind === 'note' && a.content.text === b.content.text
  if (a.content.kind === 'notLoaded' || b.content.kind !== 'diff') return a.content.kind === b.content.kind
  const [left, right] = [a.content.file, b.content.file]
  return (
    left.isNew === right.isNew &&
    left.isBinary === right.isBinary &&
    left.isTruncated === right.isTruncated &&
    left.renamedFrom === right.renamedFrom &&
    left.hunks.length === right.hunks.length &&
    left.hunks.every((hunk, index) => {
      const other = right.hunks[index]
      return (
        other !== undefined &&
        hunk.header === other.header &&
        hunk.lines.length === other.lines.length &&
        hunk.lines.every((line, at) => line.kind === other.lines[at]?.kind && line.displayText === other.lines[at]?.displayText)
      )
    })
  )
}
