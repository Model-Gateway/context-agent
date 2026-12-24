// Port of apps/macos/ContextAgent/Views/Editor/LineDiff.swift: which lines
// of a file differ from its committed text, for the marks in the editor's
// gutter. Plain values throughout. Lines count from 0, ranges end before `end`.

/** `Range<Int>`. */
export interface LineRange {
  start: number
  end: number
}

/** `TextLines`: a text cut into the lines the editor shows (and numbers): the breaks are `\n`, `\r\n` and `\r`. */
export class TextLines {
  readonly text: string
  /** Offsets where each line starts; always begins with 0. */
  readonly starts: number[]

  constructor(text: string) {
    this.text = text
    this.starts = [0]
    for (const match of text.matchAll(/\r\n|\n|\r/g)) this.starts.push(match.index + match[0].length)
  }

  get count(): number {
    return this.starts.length
  }

  start(line: number): number {
    return this.starts[line] ?? this.text.length
  }

  /** Where the line ends, its break left out. */
  contentEnd(line: number): number {
    const start = this.start(line)
    let end = this.start(line + 1)
    while (end > start && (this.text[end - 1] === '\n' || this.text[end - 1] === '\r')) end -= 1
    return end
  }

  content(line: number): string {
    return this.text.slice(this.start(line), this.contentEnd(line))
  }

  /// The characters that go in and out with `lines`. At the end of the text
  /// that is the break before them, as there is none after the last line.
  span(lines: LineRange): LineRange {
    if (lines.end < this.count) return { start: this.start(lines.start), end: this.start(lines.end) }
    return { start: lines.start === 0 ? 0 : this.contentEnd(lines.start - 1), end: this.text.length }
  }

  /** The columns a line is indented by; null for a blank one. */
  indent(line: number): number | null {
    let columns = 0
    for (const character of this.content(line)) {
      if (character === ' ') columns += 1
      else if (character === '\t') columns += 4
      else return columns
    }
    return null
  }
}

/** `LineChange`: neighbouring lines that differ from the committed text. */
export interface LineChange {
  /** Where it is in the editor; empty for deleted lines, which were before `start`. */
  lines: LineRange
  /** The committed lines in their place; empty for added ones. */
  committed: LineRange
}

/** `LineChange.kind`. */
export function lineChangeKind(change: LineChange): 'added' | 'edited' | 'deleted' {
  if (change.committed.start === change.committed.end) return 'added'
  return change.lines.start === change.lines.end ? 'deleted' : 'edited'
}

/** `LineChange.summary` (EditorGutter.swift): "Added lines 12–14", "Edited line 3", "2 lines deleted after line 7". */
export function lineChangeSummary(change: LineChange): string {
  const { start, end } = change.lines
  const numbers = end - start === 1 ? `line ${start + 1}` : `lines ${start + 1}–${end}`
  switch (lineChangeKind(change)) {
    case 'added':
      return `Added ${numbers}`
    case 'edited':
      return `Edited ${numbers}`
    case 'deleted': {
      const count = change.committed.end - change.committed.start
      return `${count === 1 ? '1 line' : `${count} lines`} deleted ${start === 0 ? 'at the start' : `after line ${start}`}`
    }
  }
}

/** `describe(_:)` (CodeEditor.swift): a mark's tooltip: what it is, and what was there before. */
export function describeLineChange(change: LineChange, committed: TextLines | null): string {
  const summary = lineChangeSummary(change)
  const kind = lineChangeKind(change)
  if (kind === 'added' || committed === null || change.committed.end > committed.count) return summary
  const shown: string[] = []
  const last = Math.min(change.committed.end, change.committed.start + 12)
  for (let line = change.committed.start; line < last; line += 1) {
    const text = Array.from(committed.content(line).replaceAll('\t', '    '))
    shown.push(text.length > 120 ? text.slice(0, 120).join('') + '…' : text.join(''))
  }
  if (change.committed.end > last) shown.push('…')
  return [summary + (kind === 'edited' ? ', before:' : ':'), '', ...shown].join('\n')
}

/// "Undo this change" (`undo(_:)` in CodeEditor.swift): the edit that puts
/// the committed lines back, as offsets into `text`.
export function undoLineChange(change: LineChange, text: TextLines, committed: TextLines): { from: number; to: number; insert: string } {
  const target = text.span(change.lines)
  const source = committed.span(change.committed)
  let insert = committed.text.slice(source.start, source.end)
  // The committed text has plain line ends, whatever the file has.
  if (text.count > 1 && text.start(1) - text.contentEnd(0) === 2) insert = insert.replaceAll('\n', '\r\n')
  return { from: target.start, to: target.end, insert }
}

/** Whether two lists of marks are the same. */
export function lineChangesEqual(a: readonly LineChange[], b: readonly LineChange[]): boolean {
  return (
    a.length === b.length &&
    a.every((change, index) => {
      const other = b[index]
      return (
        other !== undefined &&
        change.lines.start === other.lines.start &&
        change.lines.end === other.lines.end &&
        change.committed.start === other.committed.start &&
        change.committed.end === other.committed.end
      )
    })
  )
}

/** `CommittedText`: a file as the last commit has it. */
export class CommittedText {
  readonly text: string
  readonly lines: TextLines
  /** One number per distinct line, so that comparing lines is comparing numbers. */
  private readonly numbers = new Map<string, number>()
  private readonly sequence: number[] = []

  constructor(text: string) {
    this.text = text
    this.lines = new TextLines(text)
    for (let line = 0; line < this.lines.count; line += 1) {
      const content = this.lines.content(line)
      const known = this.numbers.get(content) ?? this.numbers.size
      if (known === this.numbers.size) this.numbers.set(content, known)
      this.sequence.push(known)
    }
  }

  /** `changes(in:)`: what `text` changed, from top to bottom, with an unchanged line between any two. */
  changes(text: TextLines): LineChange[] {
    // -1: a line the commit does not have, which matches none of its own.
    const fresh: number[] = []
    for (let line = 0; line < text.count; line += 1) fresh.push(this.numbers.get(text.content(line)) ?? -1)
    const diff = new LineDiff(this.sequence, fresh)
    diff.compare(0, this.sequence.length, 0, fresh.length)
    return diff.changes(this.lines, text)
  }
}

/// `LineDiff`: Myers' shortest edit script, with a limit on the work: beyond
/// it the lines found once in both texts divide the rest into smaller problems.
class LineDiff {
  private static readonly maxEdits = 800
  private readonly oldKept: boolean[]
  private readonly newKept: boolean[]

  constructor(
    private readonly old: number[],
    private readonly fresh: number[],
  ) {
    this.oldKept = new Array<boolean>(old.length).fill(false)
    this.newKept = new Array<boolean>(fresh.length).fill(false)
  }

  private keep(i: number, j: number): void {
    this.oldKept[i] = true
    this.newKept[j] = true
  }

  compare(iStart: number, iStop: number, jStart: number, jStop: number): void {
    let [i, j, iEnd, jEnd] = [iStart, jStart, iStop, jStop]
    while (i < iEnd && j < jEnd && this.old[i] === this.fresh[j]) {
      this.keep(i, j)
      i += 1
      j += 1
    }
    while (i < iEnd && j < jEnd && this.old[iEnd - 1] === this.fresh[jEnd - 1]) {
      iEnd -= 1
      jEnd -= 1
      this.keep(iEnd, jEnd)
    }
    if (i >= iEnd || j >= jEnd || this.shortestEdit(i, iEnd, j, jEnd)) return
    // Without lines to hold on to, all of it changed.
    const anchors = this.anchors(i, iEnd, j, jEnd)
    if (anchors.length === 0) return
    for (const [x, y] of anchors) {
      this.keep(x, y)
      this.compare(i, x, j, y)
      i = x + 1
      j = y + 1
    }
    this.compare(i, iEnd, j, jEnd)
  }

  /** Marks what stays; false, with nothing marked, when that takes too many edits. */
  private shortestEdit(aStart: number, aEnd: number, bStart: number, bEnd: number): boolean {
    const n = aEnd - aStart
    const m = bEnd - bStart
    const limit = Math.min(n + m, LineDiff.maxEdits)
    // `furthest[k + offset]`: how far down the old text the best path on diagonal k got.
    const offset = limit + 1
    const furthest = new Int32Array(2 * offset + 1)
    const at = (index: number) => furthest[index] ?? 0
    // The state each round started from, diagonals -(d - 1)...(d - 1).
    const rounds: Int32Array[] = []
    for (let d = 0; d <= limit; d += 1) {
      rounds.push(d === 0 ? new Int32Array() : furthest.slice(offset - d + 1, offset + d))
      for (let k = -d; k <= d; k += 2) {
        const down = k === -d || (k !== d && at(offset + k - 1) < at(offset + k + 1))
        let x = down ? at(offset + k + 1) : at(offset + k - 1) + 1
        let y = x - k
        while (x < n && y < m && this.old[aStart + x] === this.fresh[bStart + y]) {
          x += 1
          y += 1
        }
        furthest[offset + k] = x
        if (x < n || y < m) continue
        this.walkBack(rounds, aStart, n, bStart, m)
        return true
      }
    }
    return false
  }

  private walkBack(rounds: Int32Array[], aStart: number, n: number, bStart: number, m: number): void {
    let x = n
    let y = m
    for (let d = rounds.length - 1; d > 0; d -= 1) {
      const before = rounds[d] ?? new Int32Array()
      const middle = d - 1
      const k = x - y
      const down = k === -d || (k !== d && (before[middle + k - 1] ?? 0) < (before[middle + k + 1] ?? 0))
      const previousK = down ? k + 1 : k - 1
      const previousX = before[middle + previousK] ?? 0
      const previousY = previousX - previousK
      while (x > previousX && y > previousY) {
        x -= 1
        y -= 1
        this.keep(aStart + x, bStart + y)
      }
      x = previousX
      y = previousY
    }
    while (x > 0 && y > 0) {
      x -= 1
      y -= 1
      this.keep(aStart + x, bStart + y)
    }
  }

  /** The lines that are there once in either text, as many as come in the same order. */
  private anchors(aStart: number, aEnd: number, bStart: number, bEnd: number): [number, number][] {
    const once = (sequence: number[], start: number, end: number) => {
      const places = new Map<number, number>()
      for (let index = start; index < end; index += 1) {
        const line = sequence[index] ?? -1
        places.set(line, places.has(line) ? -1 : index)
      }
      return places
    }
    const inNew = once(this.fresh, bStart, bEnd)
    // A Map keeps the order of first insertion, so the pairs come sorted by their place in `old`.
    const pairs: [number, number][] = []
    for (const [line, i] of once(this.old, aStart, aEnd)) {
      const j = inNew.get(line)
      if (i >= 0 && j !== undefined && j >= 0) pairs.push([i, j])
    }
    const place = (index: number) => pairs[index]?.[1] ?? -1
    // Longest increasing run of the places in `new`: `tails[n]` ends the best one of length n + 1.
    const tails: number[] = []
    const previous = new Array<number>(pairs.length).fill(-1)
    pairs.forEach((pair, index) => {
      let low = 0
      let high = tails.length
      while (low < high) {
        const middle = (low + high) >> 1
        if (place(tails[middle] ?? -1) < pair[1]) low = middle + 1
        else high = middle
      }
      if (low > 0) previous[index] = tails[low - 1] ?? -1
      tails[low] = index
    })
    const result: [number, number][] = []
    for (let index = tails.at(-1) ?? -1; index >= 0; index = previous[index] ?? -1) {
      const pair = pairs[index]
      if (pair) result.push(pair)
    }
    return result.reverse()
  }

  // MARK: Changes

  changes(oldText: TextLines, newText: TextLines): LineChange[] {
    const changes: LineChange[] = []
    let i = 0
    let j = 0
    while (i < this.old.length || j < this.fresh.length) {
      if (i < this.old.length && j < this.fresh.length && this.oldKept[i] && this.newKept[j]) {
        i += 1
        j += 1
        continue
      }
      const iStart = i
      const jStart = j
      while (i < this.old.length && !this.oldKept[i]) i += 1
      while (j < this.fresh.length && !this.newKept[j]) j += 1
      changes.push({ lines: { start: jStart, end: j }, committed: { start: iStart, end: i } })
    }
    changes.forEach((change, index) => {
      const kind = lineChangeKind(change)
      if (kind === 'edited') return
      const side = kind === 'added' ? 'lines' : 'committed'
      const [sequence, text] = kind === 'added' ? [this.fresh, newText] : [this.old, oldText]
      const before = changes[index - 1]
      const after = changes[index + 1]
      const shift = slide(change[side], sequence, text, before ? before[side].end + 1 : 0, after ? after[side].start - 1 : sequence.length)
      changes[index] = { lines: moved(change.lines, shift), committed: moved(change.committed, shift) }
    })
    return changes
  }
}

function moved(range: LineRange, by: number): LineRange {
  return { start: range.start + by, end: range.end + by }
}

/// A new function between two others can be told as "its lines and the blank
/// one after" or as "the end of the one before, …": the same edit. How far
/// to move the block so that it starts at its outermost line.
function slide(block: LineRange, sequence: number[], text: TextLines, low: number, high: number): number {
  const reach = 400
  const count = block.end - block.start
  let top = block.start
  while (top > low && block.start - top < reach && sequence[top - 1] === sequence[top + count - 1]) top -= 1
  let best = block.start
  let bestIndent = Infinity
  for (let start = top; ; start += 1) {
    const indent = text.indent(start) ?? Number.MAX_SAFE_INTEGER
    if (indent <= bestIndent) {
      best = start
      bestIndent = indent
    }
    if (start + count >= high || start - top >= 2 * reach || sequence[start] !== sequence[start + count]) break
  }
  return best - block.start
}

// MARK: - The committed text of a file, worked out from its diffs

/** `CommittedFile`. */
export type CommittedFile =
  /** `isChanged`: git sees a difference from the file on disk. */
  | { kind: 'text'; committed: CommittedText; isChanged: boolean }
  /** The commit has no such file. */
  | { kind: 'absent' }
  /** The diffs do not fit the file (it changed meanwhile), or tell nothing. */
  | { kind: 'unknown' }

/// `CommittedFile.undo(_:on:)`: takes back the file's unstaged changes, then
/// its staged ones. `parseDiff` is made for display (it expands tabs); this
/// needs the lines as they are.
export function undoDiffs(diffs: readonly string[], text: string): CommittedFile {
  // Git compares with its own line ends where the file has Windows ones.
  let lines = brokenLines(text)
  for (const diff of diffs) {
    if (diff.length === 0) continue
    const step = undoDiff(brokenLines(diff), lines)
    if (typeof step === 'string') return { kind: step }
    lines = step
  }
  return { kind: 'text', committed: new CommittedText(lines.join('')), isChanged: diffs.some((diff) => diff.length > 0) }
}

/** Each with its "\n", which only the last can lack. */
function brokenLines(text: string): string[] {
  return text.replaceAll('\r\n', '\n').match(/[^\n]*\n|[^\n]+$/g) ?? []
}

function undoDiff(diff: string[], fresh: string[]): string[] | 'absent' | 'unknown' {
  const old: string[] = []
  // How far `fresh` has been copied or skipped.
  let position = 0
  // Lines the open hunk still has.
  let oldLeft = 0
  let newLeft = 0
  for (const [index, line] of diff.entries()) {
    if (oldLeft <= 0 && newLeft <= 0) {
      if (line.startsWith('new file mode')) return 'absent'
      if (['deleted file mode', 'Binary files', 'GIT binary', 'diff --cc'].some((prefix) => line.startsWith(prefix))) return 'unknown'
      if (!line.startsWith('@@ ')) continue
      const match = /^@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))?/.exec(line)
      if (!match) return 'unknown'
      const newCount = Number(match[3] ?? 1)
      // A hunk without new lines names the line before it.
      const start = newCount === 0 ? Number(match[2]) : Number(match[2]) - 1
      if (start < position || start > fresh.length) return 'unknown'
      for (; position < start; position += 1) old.push(fresh[position] ?? '')
      oldLeft = Number(match[1] ?? 1)
      newLeft = newCount
      continue
    }
    // "\ No newline at end of file" belongs to the line above it.
    if (line.startsWith('\\')) continue
    const content = diff[index + 1]?.startsWith('\\') ? line.slice(1, -1) : line.slice(1)
    switch (line[0]) {
      case '-':
        old.push(content)
        oldLeft -= 1
        break
      case '+':
      case ' ':
        if (fresh[position] !== content) return 'unknown'
        if (line[0] === ' ') {
          old.push(content)
          oldLeft -= 1
        }
        position += 1
        newLeft -= 1
        break
      default:
        return 'unknown'
    }
  }
  if (oldLeft !== 0 || newLeft !== 0) return 'unknown'
  for (; position < fresh.length; position += 1) old.push(fresh[position] ?? '')
  return old
}
