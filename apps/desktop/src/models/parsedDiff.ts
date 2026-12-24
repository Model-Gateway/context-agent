// Port of apps/macos/ContextAgent/Views/Changes/ParsedDiff.swift: a unified
// diff as plain data, built once per diff text.

/** `ParsedDiff.LineKind`. */
export type DiffLineKind = 'context' | 'addition' | 'deletion' | 'noNewline'

/** `ParsedDiff.Line`. */
export interface DiffLine {
  /** Unique within its parse, in order. */
  id: number
  kind: DiffLineKind
  oldNumber: number | null
  newNumber: number | null
  /** Tabs expanded; empty lines carry a single space so rows keep their height. */
  displayText: string
}

/** `ParsedDiff.Hunk`. */
export interface DiffHunk {
  /** Global hunk index across files. */
  id: number
  header: string
  lines: DiffLine[]
}

/** `ParsedDiff.File`. */
export interface DiffFile {
  id: number
  oldPath: string | null
  newPath: string | null
  isNew: boolean
  isDeleted: boolean
  isBinary: boolean
  /** The backend cut the diff (or the new file) short. */
  isTruncated: boolean
  renamedFrom: string | null
  hunks: DiffHunk[]
  additions: number
  deletions: number
}

/** `ParsedDiff`. */
export interface ParsedDiff {
  files: DiffFile[]
  additions: number
  deletions: number
  hunkCount: number
  maxLineNumber: number
  /** Longest line in characters (a cheap proxy for rendered width). */
  maxLineLength: number
}

/** `ParsedDiff.Line.marker`: " ", "+", "−" or "\". */
export function diffLineMarker(kind: DiffLineKind): string {
  switch (kind) {
    case 'context':
      return ' '
    case 'addition':
      return '+'
    case 'deletion':
      return '−'
    case 'noNewline':
      return '\\'
  }
}

/** `ParsedDiff.File.displayPath`. */
export function diffFilePath(file: DiffFile): string {
  return file.newPath ?? file.oldPath ?? 'file'
}

/** `ParsedDiff.File.lineCount`. */
export function diffFileLineCount(file: DiffFile): number {
  return file.hunks.reduce((total, hunk) => total + hunk.lines.length, 0)
}

const PROSE = new Set(['', 'md', 'markdown', 'txt', 'rst', 'log', 'csv'])

/// `ParsedDiff.Hunk.label(in:)`: "Lines 12–21, impl App": the lines after
/// the change (before it for a deletion) and what git names as their
/// surroundings.
export function diffHunkLabel(hunk: DiffHunk, path: string): string {
  let numbers = hunk.lines.flatMap((line) => (line.newNumber === null ? [] : [line.newNumber]))
  if (numbers.length === 0) numbers = hunk.lines.flatMap((line) => (line.oldNumber === null ? [] : [line.oldNumber]))
  let text = 'Changes'
  const first = numbers[0]
  const last = numbers[numbers.length - 1]
  if (first !== undefined && last !== undefined) text = first === last ? `Line ${first}` : `Lines ${first}–${last}`
  // In prose git quotes whatever line comes before.
  const name = path.slice(path.lastIndexOf('/') + 1)
  const dot = name.lastIndexOf('.')
  const extension = dot > 0 ? name.slice(dot + 1).toLowerCase() : ''
  const end = hunk.header.indexOf('@@', 2)
  if (!PROSE.has(extension) && end >= 0) {
    const context = hunk.header.slice(end + 2).replace(/^[ #]+|[ #]+$/g, '')
    if (context.length > 0) text += ', ' + context
  }
  return text
}

function makeFile(id: number, fields: Partial<DiffFile> = {}): DiffFile {
  return {
    id,
    oldPath: null,
    newPath: null,
    isNew: false,
    isDeleted: false,
    isBinary: false,
    isTruncated: false,
    renamedFrom: null,
    hunks: [],
    additions: 0,
    deletions: 0,
    ...fields,
  }
}

/** The text's lines without their breaks; a final break starts no line. */
function splitLines(text: string): string[] {
  const parts = text.split('\n')
  if (parts[parts.length - 1] === '') parts.pop()
  return parts.map((line) => (line.endsWith('\r') ? line.slice(0, -1) : line))
}

function display(text: string): string {
  if (text.length === 0) return ' '
  return text.includes('\t') ? text.replaceAll('\t', '    ') : text
}

/** `ParsedDiff.File.added`: a new, untracked file as a diff: every line added. */
export function addedDiffFile(path: string, content: string, truncated: boolean): DiffFile {
  const file = makeFile(0, { newPath: path, isNew: true, isTruncated: truncated })
  const lines = splitLines(content).map((line, index): DiffLine => ({ id: index, kind: 'addition', oldNumber: null, newNumber: index + 1, displayText: display(line) }))
  if (lines.length === 0) return file
  file.hunks = [{ id: 0, header: `@@ -0,0 +1,${lines.length} @@`, lines }]
  file.additions = lines.length
  return file
}

/** `ParsedDiff.parse`. */
export function parseDiff(text: string): ParsedDiff {
  const result: ParsedDiff = { files: [], additions: 0, deletions: 0, hunkCount: 0, maxLineNumber: 0, maxLineLength: 0 }
  let current: DiffFile | null = null
  let hunk: DiffHunk | null = null
  let oldLine = 0
  let newLine = 0
  let nextLineId = 0
  // In a merge conflict's combined diff, whose format is another one.
  let skipping = false

  const open = (fields: Partial<DiffFile> = {}): DiffFile => {
    const file = makeFile(result.files.length, fields)
    result.files.push(file)
    return file
  }

  for (const line of splitLines(text)) {
    if (line.startsWith('diff --cc ') || line.startsWith('diff --combined ')) {
      current = null
      hunk = null
      skipping = true
      continue
    }
    if (line.startsWith('diff --git ')) {
      hunk = null
      skipping = false
      const rest = line.slice('diff --git '.length)
      const split = rest.indexOf(' b/')
      current = split >= 0 ? open({ oldPath: stripPrefix(rest.slice(0, split), 'a/'), newPath: rest.slice(split + 3) }) : open({ newPath: rest })
      continue
    }
    if (skipping) continue

    if (line.startsWith('@@')) {
      current ??= open()
      const starts = hunkStarts(line)
      oldLine = starts.old
      newLine = starts.new
      hunk = { id: result.hunkCount, header: line, lines: [] }
      current.hunks.push(hunk)
      result.hunkCount += 1
      continue
    }

    if (hunk === null) {
      // File header area (or a diff without `diff --git`).
      if (current === null) {
        if (line.length === 0) continue
        current = open()
      }
      if (line.startsWith('--- ')) {
        const path = line.slice(4)
        if (path === '/dev/null') current.isNew = true
        else current.oldPath = stripPrefix(path, 'a/')
      } else if (line.startsWith('+++ ')) {
        const path = line.slice(4)
        if (path === '/dev/null') current.isDeleted = true
        else current.newPath = stripPrefix(path, 'b/')
      } else if (line.startsWith('new file mode')) {
        current.isNew = true
      } else if (line.startsWith('deleted file mode')) {
        current.isDeleted = true
      } else if (line.startsWith('rename from ')) {
        current.renamedFrom = line.slice('rename from '.length)
      } else if (line.startsWith('rename to ')) {
        current.newPath = line.slice('rename to '.length)
      } else if (line.startsWith('Binary files') || line.startsWith('GIT binary patch')) {
        current.isBinary = true
      }
      continue
    }

    const entry: DiffLine = { id: nextLineId, kind: 'context', oldNumber: null, newNumber: null, displayText: '' }
    if (line.startsWith('\\')) {
      entry.kind = 'noNewline'
      entry.displayText = display(line)
    } else if (line.startsWith('+')) {
      entry.kind = 'addition'
      entry.newNumber = newLine
      entry.displayText = display(line.slice(1))
      newLine += 1
      result.additions += 1
      if (current) current.additions += 1
    } else if (line.startsWith('-')) {
      entry.kind = 'deletion'
      entry.oldNumber = oldLine
      entry.displayText = display(line.slice(1))
      oldLine += 1
      result.deletions += 1
      if (current) current.deletions += 1
    } else {
      entry.oldNumber = oldLine
      entry.newNumber = newLine
      entry.displayText = display(line.startsWith(' ') ? line.slice(1) : line)
      oldLine += 1
      newLine += 1
    }
    nextLineId += 1
    result.maxLineNumber = Math.max(result.maxLineNumber, oldLine, newLine)
    result.maxLineLength = Math.max(result.maxLineLength, entry.displayText.length)
    hunk.lines.push(entry)
  }
  return result
}

/** `@@ -12,7 +12,8 @@` → 12 and 12; missing numbers default to 1. */
function hunkStarts(line: string): { old: number; new: number } {
  const match = /^@@+ -(\d+)(?:,\d+)? \+(\d+)/.exec(line)
  return { old: match ? Number(match[1]) : 1, new: match ? Number(match[2]) : 1 }
}

function stripPrefix(path: string, prefix: string): string {
  return path.startsWith(prefix) ? path.slice(prefix.length) : path
}
