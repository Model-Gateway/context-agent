// Port of apps/macos/ContextAgent/Views/Chat/TranscriptItemViews.swift: the
// assistant's markdown message and the muted notices. The user's message is
// UserMessageView.tsx; the cards have files of their own.
//
// Also the helpers the Swift file shares with the other transcript views:
// `TranscriptTime`, `TranscriptHighlight`, `TranscriptPlainText`, and the
// React stand-in for SwiftUI's `\.fileReferences` environment value
// (`FileReferencesContext` / `useFileReferences`), which ChatView provides.

import { createContext, memo, useContext, useRef, useState, type ReactNode } from 'react'
import { ContextMenu } from '../../components/ContextMenu'
import { CopyButton } from '../../components/CopyButton'
import { DisclosureRow } from '../../components/DisclosureRow'
import type { MenuItems } from '../../components/Menu'
import type { FileReferenceContext } from '../../markdown/fileReferences'
import { MarkdownView } from '../../markdown/MarkdownView'
import type { AssistantTurn, NoticeItem } from '../../models/transcript'
import { useApp } from '../../state/app'
import { Icon } from '../../theme/icons'
import { ReportResponsePopover, useReport } from './ReportResponse'
import styles from './TranscriptItemViews.module.css'

// MARK: - File references (the `\.fileReferences` environment value)

/// `EnvironmentValues.fileReferences` (Markdown/FileReferences.swift): the
/// chat's project context for file chips in rendered markdown. ChatView
/// provides it (memoised on the project root, as the Swift context compares
/// equal by root); every `MarkdownView` under the chat reads it with
/// `useFileReferences()` and passes it as `files`.
export const FileReferencesContext = createContext<FileReferenceContext | null>(null)

/** The chat's `FileReferenceContext`, or null outside a ChatView. */
export function useFileReferences(): FileReferenceContext | null {
  return useContext(FileReferencesContext)
}

// MARK: - Assistant message

export interface AssistantMessageViewProps {
  turn: AssistantTurn
  /** The project of the run; null hides Report (every message but the chat's last reply, sub-agent views). */
  projectId?: string | null
  /** The run's footer follows with the same actions: no toolbar here. */
  hasFooter?: boolean
}

/**
 * `AssistantMessageView` (TranscriptItemViews.swift): left-aligned markdown
 * without a card. A message in the middle of a run shows its time and Copy
 * at the top right on hover; the context menu offers Copy as Markdown, Copy
 * as plain text and, on the chat's last reply, Report response….
 */
export const AssistantMessageView = memo(function AssistantMessageView({ turn, projectId = null, hasFooter = false }: AssistantMessageViewProps) {
  const files = useFileReferences()
  const canRun = useApp((state) => state.selectedProjectId !== null)
  const report = useReport(turn, projectId)
  const reportAnchor = useRef<HTMLSpanElement>(null)
  const clock = TranscriptTime.clock(turn.date)

  const menu = (): MenuItems => {
    const app = useApp.getState()
    return [
      { label: 'Copy as Markdown', icon: 'copy', onSelect: () => app.copyToPasteboard(turn.text) },
      { label: 'Copy as plain text', icon: 'file', onSelect: () => app.copyToPasteboard(TranscriptPlainText.strip(turn.text)) },
      report.entry && { type: 'separator' },
      report.entry,
    ]
  }

  return (
    <ContextMenu items={menu}>
      {/* The whole message width counts as hovered, not only the glyphs:
          otherwise the blank space on the way to the toolbar would hide it. */}
      <div className={styles.assistant} role="group" aria-label={`Assistant, ${clock}`}>
        <MarkdownView markdown={turn.text} files={files} onRunCommand={canRun ? runInTerminal : undefined} />
        {!turn.isStreaming && !hasFooter ? (
          <div className={styles.toolbar}>
            <span className={styles.toolbarClock}>{clock}</span>
            <CopyButton text={turn.text} label="Copy as Markdown" />
          </div>
        ) : null}
        <span ref={reportAnchor} className={styles.reportAnchor} aria-hidden="true" />
        <ReportResponsePopover report={report} turn={turn} projectId={projectId} anchorRef={reportAnchor} />
      </div>
    </ContextMenu>
  )
})

/** `AppState.runInTerminal`: a code block's play button (stable, so memoised markdown keeps its blocks). */
export function runInTerminal(command: string): void {
  useApp.getState().runInTerminal(command)
}

// MARK: - Notice

export interface NoticeViewProps {
  item: NoticeItem
  /** Find-in-chat query; matching runs are highlighted. */
  highlight?: string | null
}

/**
 * `NoticeView` (TranscriptItemViews.swift): muted 13 px lines
 * (`text-tertiary`); an error is dark, with a red sign. Low-value `detailLines` (task
 * boundary notes, checkpoints) sit behind a disclosure.
 */
export const NoticeView = memo(function NoticeView({ item, highlight = null }: NoticeViewProps) {
  const [detailsExpanded, setDetailsExpanded] = useState(false)
  const lineClass = [styles.noticeLine, item.isError ? styles.noticeError : '', 'selectable'].filter(Boolean).join(' ')
  return (
    <div className={styles.notice}>
      {item.lines.map((line, index) => (
        <div key={index} className={styles.noticeRow}>
          {item.isError ? <Icon name="warning" size={11} className={styles.noticeIcon} aria-label="Error" /> : null}
          <span className={lineClass}>{TranscriptHighlight.render(line, highlight, styles.hit)}</span>
        </div>
      ))}
      {item.detailLines.length > 0 ? (
        <DisclosureRow
          expanded={detailsExpanded}
          onToggle={setDetailsExpanded}
          className={styles.noticeDisclosure}
          label={<span className={styles.noticeDetailsLabel}>{noticeDetailsLabel(item)}</span>}
        >
          <div className={styles.noticeDetails}>
            {item.detailLines.map((line, index) => (
              <span key={index} className={lineClass}>
                {TranscriptHighlight.render(line, highlight, styles.hit)}
              </span>
            ))}
          </div>
        </DisclosureRow>
      ) : null}
    </div>
  )
})

/// "2 more notes" under visible lines; with nothing above, the disclosure is
/// the whole notice and says so.
function noticeDetailsLabel(item: NoticeItem): string {
  const count = item.detailLines.length
  if (item.lines.length === 0) return `Run notes · ${count}`
  return `${count} more note${count === 1 ? '' : 's'}`
}

// MARK: - Helpers shared by the transcript views

const clockFormat = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' })
const dayFormat = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric' })
const dayYearFormat = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric' })

function sameDay(a: Date, b: Date): boolean {
  return a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate()
}

/** `TranscriptTime` (TranscriptItemViews.swift). */
export const TranscriptTime = {
  /** "3:42 PM" (the user's locale, like `date.formatted(date: .omitted, time: .shortened)`). */
  clock(date: Date): string {
    return clockFormat.format(date)
  },

  /** `Calendar.isDate(_:inSameDayAs:)`. */
  sameDay,

  /** `Calendar.isDateInToday`. */
  isToday(date: Date, now: Date = new Date()): boolean {
    return sameDay(date, now)
  },

  /** "Today", "Yesterday", "Oct 12", "Oct 12, 2024". */
  dayLabel(date: Date, now: Date = new Date()): string {
    if (sameDay(date, now)) return 'Today'
    const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1)
    if (sameDay(date, yesterday)) return 'Yesterday'
    if (date.getFullYear() === now.getFullYear()) return dayFormat.format(date)
    return dayYearFormat.format(date)
  },
}

/** One run of `TranscriptHighlight.runs`: plain text or a match. */
export interface HighlightRun {
  text: string
  hit: boolean
}

/// A string folded for `[.caseInsensitive, .diacriticInsensitive]`
/// comparison, with each folded UTF-16 unit's range in the original.
interface Folded {
  text: string
  starts: number[]
  ends: number[]
}

/** Plain ASCII folds by lowercasing alone (no code point above U+007F). */
function isASCII(text: string): boolean {
  for (let i = 0; i < text.length; i += 1) if (text.charCodeAt(i) > 0x7f) return false
  return true
}

/** Case- and diacritic-folded text (no position map: counting only). */
function foldPlain(text: string): string {
  if (isASCII(text)) return text.toLowerCase()
  return text.normalize('NFD').replace(/\p{M}+/gu, '').toLowerCase()
}

function foldMapped(text: string): Folded {
  if (isASCII(text)) {
    const starts: number[] = []
    const ends: number[] = []
    for (let i = 0; i < text.length; i += 1) {
      starts.push(i)
      ends.push(i + 1)
    }
    return { text: text.toLowerCase(), starts, ends }
  }
  let out = ''
  const starts: number[] = []
  const ends: number[] = []
  let index = 0
  for (const character of text) {
    const folded = character.normalize('NFD').replace(/\p{M}+/gu, '').toLowerCase()
    for (let k = 0; k < folded.length; k += 1) {
      starts.push(index)
      ends.push(index + character.length)
    }
    out += folded
    index += character.length
  }
  return { text: out, starts, ends }
}

/** `TranscriptHighlight` (TranscriptItemViews.swift): find-in-chat highlighting for plain text. */
export const TranscriptHighlight = {
  /** Number of case- and diacritic-insensitive occurrences of `query` in `text`. */
  occurrences(query: string, text: string): number {
    if (query.length === 0) return 0
    const needle = foldPlain(query)
    if (needle.length === 0) return 0
    const haystack = foldPlain(text)
    let count = 0
    let cursor = haystack.indexOf(needle)
    while (cursor >= 0) {
      count += 1
      cursor = haystack.indexOf(needle, cursor + needle.length)
    }
    return count
  },

  /** `text` split into plain runs and the case-insensitive occurrences of `query`. */
  runs(text: string, query: string | null | undefined): HighlightRun[] {
    if (!query) return [{ text, hit: false }]
    const needle = foldPlain(query)
    if (needle.length === 0) return [{ text, hit: false }]
    const folded = foldMapped(text)
    const runs: HighlightRun[] = []
    let cursor = 0
    let search = folded.text.indexOf(needle)
    while (search >= 0) {
      const start = folded.starts[search] ?? text.length
      const end = folded.ends[search + needle.length - 1] ?? text.length
      if (start >= cursor && end > start) {
        if (start > cursor) runs.push({ text: text.slice(cursor, start), hit: false })
        runs.push({ text: text.slice(start, end), hit: true })
        cursor = end
      }
      search = folded.text.indexOf(needle, search + needle.length)
    }
    if (cursor < text.length) runs.push({ text: text.slice(cursor), hit: false })
    return runs
  },

  /// `attributed(_:query:)`: `text` with every occurrence of `query` on a
  /// `warning` background (`hitClassName` styles the `<mark>`).
  render(text: string, query: string | null | undefined, hitClassName?: string): ReactNode {
    if (!query) return text
    const runs = TranscriptHighlight.runs(text, query)
    if (runs.length === 1 && runs[0] && !runs[0].hit) return text
    return runs.map((run, index) =>
      run.hit ? (
        <mark key={index} className={hitClassName}>
          {run.text}
        </mark>
      ) : (
        <span key={index}>{run.text}</span>
      ),
    )
  },
}

/// `TranscriptPlainText` (TranscriptItemViews.swift): "Copy as plain text",
/// a conservative markdown stripper (emphasis, code spans, headings, links,
/// fences, quote markers). Lists keep their markers.
export const TranscriptPlainText = {
  strip(markdown: string): string {
    const out: string[] = []
    let inFence = false
    for (const rawLine of markdown.split('\n')) {
      let line = rawLine
      const trimmed = line.trim()
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        inFence = !inFence
        continue
      }
      if (inFence) {
        out.push(line)
        continue
      }
      if (trimmed === '---' || trimmed === '***' || trimmed === '___') {
        out.push('')
        continue
      }
      line = line.replace(/^\s{0,3}#{1,6}\s+/, '')
      line = line.replace(/^\s{0,3}>\s?/, '')
      line = line.replace(/!?\[([^\]]*)\]\([^)]*\)/g, '$1')
      line = line.replace(/`([^`]*)`/g, '$1')
      line = line.replace(/\*\*([^*]+)\*\*/g, '$1')
      line = line.replace(/__([^_]+)__/g, '$1')
      line = line.replace(/(?<![\w*])\*([^*\n]+)\*(?![\w*])/g, '$1')
      line = line.replace(/(?<![\w_])_([^_\n]+)_(?![\w_])/g, '$1')
      out.push(line)
    }
    return out.join('\n')
  },
}
