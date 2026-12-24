// Port of apps/macos/ContextAgent/Views/Chat/TranscriptEntries.swift: the
// transcript as it is drawn. What the reducer committed step by step
// (reasoning, tool groups, answered approvals, run notes) reads as one quiet
// line per stretch of work, so several `TranscriptItem`s can share one row.
// Messages, cards and notices stay rows of their own.

import { relativePath } from './attachments'
import { lineChanges, pathArgument, type LineChanges } from './toolMetadata'
import {
  approvalIsPending,
  noticeIsEmpty,
  type ApprovalItem,
  type AssistantTurn,
  type NoticeItem,
  type ToolCallItem,
  type ToolGroup,
  type TranscriptItem,
  type UserTurn,
} from './transcript'

/// `ActivityStep`: one stretch of work between two messages, step by step.
/// The items are their own payloads, so a step is the item itself: an
/// assistant turn is its reasoning, a notice its run notes.
export type ActivityStep = AssistantTurn | ToolGroup | ApprovalItem | NoticeItem

/** `ActivityStep.init?(_:)`. */
export function activityStep(item: TranscriptItem): ActivityStep | null {
  switch (item.kind) {
    case 'assistant':
    case 'tools':
    case 'approval':
    case 'notice':
      return item
    case 'user':
    case 'agents':
    case 'outcome':
      return null
  }
}

/** `ActivityStep.activityId(_:)`. */
export function activityId(stepId: string): string {
  return 'activity-' + stepId
}

/** `TranscriptEntry`: one row of the transcript: the committed items it stands for, by index. */
export interface TranscriptEntry {
  id: string
  indices: number[]
  /// The items are the steps of one activity line; otherwise the row is one
  /// item (a reply's reasoning belongs to the line above it).
  isActivity: boolean
}

/** `TranscriptLayout`. */
export interface TranscriptLayout {
  entries: TranscriptEntry[]
  /// While a run is going, the steps of its latest activity: the live turn
  /// draws them in one line with what is still streaming.
  tail: number[]
}

/// `TranscriptLayout(items:isRunning:)`: the rows of a transcript. Built
/// from the items' kinds alone, once per committed change: nothing here
/// reads what a run is streaming.
export function transcriptLayout(items: readonly TranscriptItem[], isRunning: boolean): TranscriptLayout {
  const entries: TranscriptEntry[] = []
  let open: number[] = []
  // Run notes alone make no line: they wait for the work they belong to.
  let hasWork = false

  const close = (notesToo = false) => {
    if (!hasWork && !(notesToo && open.length > 0)) return
    entries.push({ id: rowId(open, items), indices: open, isActivity: true })
    open = []
    hasWork = false
  }

  items.forEach((item, index) => {
    switch (item.kind) {
      case 'assistant':
        if (item.reasoning.length > 0) {
          open.push(index)
          hasWork = true
        }
        if (item.text.length === 0) return
        close()
        break
      case 'tools':
        open.push(index)
        hasWork = true
        return
      case 'approval':
        if (!approvalIsPending(item)) {
          open.push(index)
          hasWork = true
          return
        }
        close()
        break
      case 'notice':
        if (isNotes(item) && !noticeIsEmpty(item)) {
          open.push(index)
          return
        }
        close()
        break
      case 'agents':
        close()
        break
      case 'user':
      case 'outcome':
        close(true)
        break
    }
    entries.push({ id: item.id, indices: [index], isActivity: false })
  })
  if (isRunning) return { entries, tail: open }
  close(true)
  return { entries, tail: [] }
}

/** `TranscriptLayout.entryIndex(ofItem:)`: the row that shows the item at `index`: a reply rather than its reasoning. */
export function layoutEntryIndex(layout: TranscriptLayout, index: number): number | null {
  for (let row = layout.entries.length - 1; row >= 0; row -= 1) {
    if (layout.entries[row]?.indices.includes(index)) return row
  }
  return null
}

/// Named after the first step of work, which keeps its id from the moment it
/// starts streaming: what the user opened stays open.
function rowId(steps: number[], items: readonly TranscriptItem[]): string {
  const first = steps.find((index) => !isNotes(items[index])) ?? steps[0] ?? 0
  return activityId(items[first]?.id ?? '')
}

/** Checkpoints and task-boundary notes, nothing the user has to read. */
export function isNotes(item: TranscriptItem | undefined): boolean {
  return item?.kind === 'notice' && !item.isError && item.lines.length === 0
}

// MARK: - The run

/// `ActivityMemory`: what is open in one chat's transcript, kept while its
/// rows come and go, plus `RunContext`'s counts. Not reactive: a row reads
/// it when it appears and writes it when it is opened or closed.
export class ActivityMemory {
  /** Ids of the activity lines that are open. */
  readonly lines = new Set<string>()
  /** Ids of the tool calls whose details are open. */
  readonly calls = new Set<string>()
  /** Lines changed per file, by outcome id. */
  readonly changes = new Map<string, ReadonlyMap<string, LineChanges>>()
}

/** `RunContext`: what the row of a finished run needs from the rest of its turn. */
export interface RunContext {
  /** The message that started the run. */
  prompt: UserTurn | null
  /** The run's last reply. */
  reply: AssistantTurn | null
  /// Lines added and removed per file by the run's edits; a file is missing
  /// when that is not known (a command changed it, or it was overwritten).
  changes: ReadonlyMap<string, LineChanges>
  /** Nothing was said after this run. */
  isLast: boolean
}

/** `RunContext(items:outcomeAt:root:memory:)`: reads back from the outcome at `index` to the message that started it. */
export function runContext(items: readonly TranscriptItem[], index: number, root: string, memory: ActivityMemory | null = null): RunContext {
  const context: RunContext = {
    prompt: null,
    reply: null,
    changes: new Map(),
    isLast: !items.slice(index + 1).some((item) => item.kind === 'user'),
  }
  const outcome = items[index]
  if (outcome?.kind !== 'outcome') return context
  const calls: ToolCallItem[] = []
  search: for (let i = index - 1; i >= 0; i -= 1) {
    const item = items[i]
    switch (item?.kind) {
      case 'user':
        if (item.isRuntime || item.isSteering) break
        context.prompt = item
        break search
      case 'outcome':
        break search
      case 'assistant':
        if (context.reply === null && item.text.length > 0) context.reply = item
        break
      case 'tools':
        calls.push(...item.calls)
        break
      case 'agents':
        for (const agent of item.agents) calls.push(...agent.calls)
        break
      default:
        break
    }
  }
  const files = outcome.outcome.modified_files
  if (files.length === 0) return context
  // Nothing a finished run edited changes any more: counted once.
  const known = memory?.changes.get(outcome.id)
  context.changes = known ?? changesOf(calls, new Set(files), root)
  if (!known) memory?.changes.set(outcome.id, context.changes)
  return context
}

function changesOf(calls: ToolCallItem[], files: Set<string>, root: string): Map<string, LineChanges> {
  const found = new Map<string, LineChanges>()
  const unknown = new Set<string>()
  for (const call of calls) {
    if (call.status !== 'succeeded' || (call.name !== 'write_file' && call.name !== 'apply_patch')) continue
    const argument = pathArgument(call)
    if (argument === null) continue
    let path = relativePath(argument, root)
    if (path.startsWith('./')) path = path.slice(2)
    // The runtime names files with "/", a model on Windows may not.
    if (!files.has(path)) path = path.replaceAll('\\', '/')
    if (!files.has(path)) continue
    const lines = lineChanges(call)
    // An overwrite's old lines are not in the call.
    if (lines === null || call.summary.startsWith('replaced')) {
      unknown.add(path)
      continue
    }
    const sum = found.get(path) ?? { added: 0, removed: 0 }
    found.set(path, { added: sum.added + lines.added, removed: sum.removed + lines.removed })
  }
  for (const path of unknown) found.delete(path)
  return found
}
