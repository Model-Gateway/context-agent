// Port of apps/macos/ContextAgent/Views/Chat/ToolTimelineView.swift: the
// calls of one tool group, and two small pieces the other cards share
// (`LiveDuration`, `pathMenuItems`).

import { memo, useCallback, useEffect, useState } from 'react'
import { ContextMenu } from '../../components/ContextMenu'
import { Fade } from '../../components/Fade'
import { LineCounts, spokenLineCounts } from '../../components/LineCounts'
import type { MenuItem } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { revealLabel } from '../../components/platform'
import { Tooltip } from '../../components/Tooltip'
import { abbreviate, lineChanges, pathArgument, rowLabel, toolInfo } from '../../models/toolMetadata'
import { TranscriptFormat, type ToolCallItem, type ToolGroup, type ToolGroupTerminal } from '../../models/transcript'
import type { ActivityMemory } from '../../models/transcriptLayout'
import { useApp, type PathAction } from '../../state/app'
import type { ChatState } from '../../state/chat'
import { projectById, selectedProject } from '../../state/selectors'
import { Icon, type IconName } from '../../theme/icons'
import { ActivitySpinner } from './ActivitySpinner'
import { ToolOutputView } from './ToolOutputView'
import styles from './ToolTimelineView.module.css'

const ROW_ICON_SIZE = 11.5

function cx(...names: Array<string | false | null | undefined>): string {
  return names.filter(Boolean).join(' ')
}

export interface ToolTimelineViewProps {
  group: ToolGroup
  /** The chat the group belongs to; path actions resolve against its project (else the selected one). */
  chat?: ChatState
  /** Keeps opened calls open while the rows come and go. */
  memory?: ActivityMemory | null
}

/**
 * `ToolTimelineView` of the macOS app: one row per call (icon, verb and
 * target, lines changed) and a last "Stopped" / "Failed" / "Blocked" row
 * when the group ended that way. Clicking a row opens its `ToolOutputView`
 * card; rows whose target is a path get a context menu.
 */
export function ToolTimelineView({ group, chat, memory = null }: ToolTimelineViewProps) {
  const projectId = chat?.projectId ?? null
  const reveal = useCallback(
    (path: string, action: PathAction) => {
      const state = useApp.getState()
      const project = (projectId !== null ? projectById(state, projectId) : null) ?? selectedProject(state)
      if (!project) return
      state.reveal(path, project, action)
    },
    [projectId],
  )

  return (
    <div className={styles.rows}>
      {group.calls.map((call) => (
        <ToolRow key={call.id} call={call} memory={memory} onReveal={reveal} />
      ))}
      {group.terminal !== null && group.terminal !== 'done' ? <TerminalRow terminal={group.terminal} /> : null}
    </div>
  )
}

// MARK: - Call row

interface ToolRowProps {
  call: ToolCallItem
  memory: ActivityMemory | null
  onReveal: (path: string, action: PathAction) => void
}

/// One call and its card. A live group is drawn anew on every streamed
/// event; a call is replaced when it changes, so rows of the others keep
/// their output.
const ToolRow = memo(function ToolRow({ call, memory, onReveal }: ToolRowProps) {
  const [isExpanded, setExpanded] = useState(() => memory?.calls.has(call.id) === true)
  const toggle = () => {
    if (isExpanded) memory?.calls.delete(call.id)
    else memory?.calls.add(call.id)
    setExpanded(!isExpanded)
  }

  const meta = toolInfo(call.name)
  const isRunning = call.status === 'running'
  const isFailed = call.status === 'failed'
  const waitingForApproval = isRunning && call.approvalRequestId !== null
  const label = rowLabel(call).replaceAll('`', '')
  // A failed call changed nothing.
  const changes = isFailed ? null : lineChanges(call)

  let detail: { text: string; tint: string } | null = null
  if (isFailed) {
    const summary = abbreviate(call.summary, 160)
    detail = { text: summary.length === 0 ? 'failed' : `failed · ${summary}`, tint: 'var(--danger)' }
  } else if (waitingForApproval) {
    detail = { text: 'Waiting for approval', tint: 'var(--warning)' }
  }

  const status = waitingForApproval ? 'waiting for approval' : call.status
  const lines = changes ? spokenLineCounts(changes.added, changes.removed) : ''

  let icon = <Icon name={meta.icon} size={ROW_ICON_SIZE} />
  if (waitingForApproval) icon = <Icon name="approval" size={ROW_ICON_SIZE} />
  else if (isRunning) icon = <ActivitySpinner />

  const button = (
    <button
      type="button"
      className={cx(styles.row, isExpanded && styles.expanded)}
      aria-expanded={isExpanded}
      aria-label={[label, lines, meta.category, status].filter(Boolean).join(', ')}
      onClick={toggle}
    >
      <span className={cx(styles.iconSlot, isFailed && styles.failed, waitingForApproval && styles.waiting)} aria-hidden="true">
        {icon}
      </span>
      <span className={styles.labels}>
        <MiddleTruncate text={label} className={styles.label} />
        {detail ? (
          <span className={styles.detail} style={{ color: detail.tint }}>
            {detail.text}
          </span>
        ) : null}
      </span>
      {!isRunning && call.durationMs !== null ? <span className={styles.duration}>{TranscriptFormat.durationMs(call.durationMs)}</span> : null}
      {changes ? <LineCounts added={changes.added} removed={changes.removed} weight={400} /> : null}
    </button>
  )

  const path = pathArgument(call)
  const withTooltip = <Tooltip content={call.summary.length === 0 ? label : call.summary}>{button}</Tooltip>
  return (
    <div className={styles.callBlock}>
      {path === null ? withTooltip : <ContextMenu items={() => pathMenuItems((action) => onReveal(path, action))}>{withTooltip}</ContextMenu>}
      <Fade show={isExpanded}>
        <div className={styles.card}>
          <ToolOutputView call={call} />
        </div>
      </Fade>
    </div>
  )
})

// MARK: - Terminal row

const TERMINALS: Record<Exclude<ToolGroupTerminal, 'done'>, { label: string; icon: IconName; tint: string }> = {
  stopped: { label: 'Stopped', icon: 'stopped', tint: 'var(--text-secondary)' },
  failed: { label: 'Failed', icon: 'failed', tint: 'var(--danger)' },
  blocked: { label: 'Blocked', icon: 'approval', tint: 'var(--warning)' },
}

function TerminalRow({ terminal }: { terminal: Exclude<ToolGroupTerminal, 'done'> }) {
  const { label, icon, tint } = TERMINALS[terminal]
  return (
    <div className={styles.terminalRow} role="note" aria-label={`Tools ${label.toLowerCase()}`}>
      <span className={styles.iconSlot} style={{ color: tint }} aria-hidden="true">
        <Icon name={icon} size={ROW_ICON_SIZE} />
      </span>
      <span className={styles.label}>{label}</span>
    </div>
  )
}

// MARK: - Shared pieces

/** The context menu of a row that names a file (tool calls, changed files). */
export function pathMenuItems(perform: (action: PathAction) => void): MenuItem[] {
  return [
    { label: 'Show in Changes', icon: 'changes', onSelect: () => perform('showInChanges') },
    { label: 'Open in Editor', icon: 'editor', onSelect: () => perform('openInEditor') },
    { label: revealLabel, icon: 'reveal', onSelect: () => perform('revealInFileManager') },
    { label: 'Open in default app', icon: 'openFull', onSelect: () => perform('openWithEditor') },
    { type: 'separator' },
    { label: 'Copy path', icon: 'copy', onSelect: () => perform('copyPath') },
  ]
}

/** Re-renders every `intervalMs` while `active` (`TimelineView(.periodic(by: 1))`); returns the time. */
function useNow(active: boolean, intervalMs = 1000): number {
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    if (!active) return
    setNow(Date.now())
    const timer = window.setInterval(() => setNow(Date.now()), intervalMs)
    return () => window.clearInterval(timer)
  }, [active, intervalMs])
  return now
}

export interface LiveDurationProps {
  startedAt: Date
  endedAt: Date | null
  /** Ticks once a second while true (the open group's / running agent's clock). */
  running: boolean
}

/**
 * The elapsed-time text of the agents card and its rows:
 * `TranscriptFormat.duration` of the running clock (once a second), or of
 * the final duration ("<1s" for groups that finished in milliseconds).
 * Only this text re-renders on each tick.
 */
export function LiveDuration({ startedAt, endedAt, running }: LiveDurationProps) {
  const now = useNow(running)
  const end = running ? now : (endedAt?.getTime() ?? now)
  return <>{TranscriptFormat.duration(Math.max(0, (end - startedAt.getTime()) / 1000))}</>
}
