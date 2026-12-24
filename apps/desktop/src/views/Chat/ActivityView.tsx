// Port of apps/macos/ContextAgent/Views/Chat/ActivityView.swift: one stretch
// of work as a quiet line, and what opens under it.

import { memo, useEffect, useState } from 'react'
import { Fade } from '../../components/Fade'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { activitySummary, activityText, type ActivityAction } from '../../models/activitySummary'
import { TranscriptFormat, type AssistantTurn, type ToolGroup } from '../../models/transcript'
import type { ActivityMemory, ActivityStep } from '../../models/transcriptLayout'
import type { ChatState } from '../../state/chat'
import { Icon } from '../../theme/icons'
import { ActivitySpinner } from './ActivitySpinner'
import { SteadyText } from './AgentTimelineView'
import { ResolvedLine } from './ApprovalCardView'
import { ThinkingView } from './ThinkingView'
import { ToolTimelineView } from './ToolTimelineView'
import styles from './ActivityView.module.css'

export interface ActivityViewProps {
  id: string
  /** Committed steps. */
  steps: readonly ActivityStep[]
  /// What the run is still adding, drawn after `steps`. Apart from them so
  /// that a streamed event never touches (or compares) the committed ones.
  liveTools?: ToolGroup | null
  liveThinking?: AssistantTurn | null
  action?: ActivityAction | null
  /** The find cursor is on one of the steps: they open. */
  isCurrentMatch?: boolean
  memory?: ActivityMemory | null
  chat: ChatState
}

/**
 * `ActivityView`: "Thought for 4s, read 5 files ›" once a stretch of work is
 * over, a small spinner and the current step while it runs. Both forms are
 * 22 px tall, so nothing moves when one becomes the other. A click opens what
 * is behind it: the reasoning, each tool call with its arguments and output,
 * answered approvals and run notes.
 */
export const ActivityView = memo(function ActivityView({ id, steps, liveTools = null, liveThinking = null, action = null, isCurrentMatch = false, memory = null, chat }: ActivityViewProps) {
  const [isExpanded, setExpanded] = useState(() => isCurrentMatch || memory?.lines.has(id) === true)
  const [wasMatch, setWasMatch] = useState(isCurrentMatch)
  if (wasMatch !== isCurrentMatch) {
    setWasMatch(isCurrentMatch)
    if (isCurrentMatch) setExpanded(true)
  }

  useEffect(() => {
    if (isExpanded) memory?.lines.add(id)
    else memory?.lines.delete(id)
  }, [isExpanded, memory, id])

  const all: ActivityStep[] = [...steps]
  if (liveTools) all.push(liveTools)
  if (liveThinking) all.push(liveThinking)
  if (all.length === 0) {
    return (
      <div className={styles.activity}>
        <div className={styles.line}>{action ? <ActionText action={action} /> : null}</div>
      </div>
    )
  }

  return (
    <div className={styles.activity}>
      <button
        type="button"
        className={[styles.line, styles.button, isExpanded ? styles.expanded : ''].filter(Boolean).join(' ')}
        aria-expanded={isExpanded}
        onClick={() => setExpanded((value) => !value)}
      >
        {action ? <ActionText action={action} /> : <SummaryText steps={all} />}
        <Icon name="chevronRight" size={10.5} className={[styles.chevron, action ? styles.chevronOnHover : ''].filter(Boolean).join(' ')} />
      </button>
      <Fade show={isExpanded} className={styles.opening}>
        <div className={styles.details}>
          {all.map((step) => (
            <Step key={step.id} step={step} isAlone={all.length === 1} memory={memory} chat={chat} />
          ))}
        </div>
      </Fade>
    </div>
  )
}, isSame)

function isSame(previous: ActivityViewProps, next: ActivityViewProps): boolean {
  return (
    previous.id === next.id &&
    previous.chat === next.chat &&
    previous.memory === next.memory &&
    (previous.isCurrentMatch ?? false) === (next.isCurrentMatch ?? false) &&
    (previous.liveTools ?? null) === (next.liveTools ?? null) &&
    (previous.liveThinking ?? null) === (next.liveThinking ?? null) &&
    sameAction(previous.action ?? null, next.action ?? null) &&
    previous.steps.length === next.steps.length &&
    previous.steps.every((step, index) => step === next.steps[index])
  )
}

function sameAction(a: ActivityAction | null, b: ActivityAction | null): boolean {
  if (a === null || b === null) return a === b
  return a.text === b.text && a.since?.getTime() === b.since?.getTime() && a.isWorking === b.isWorking
}

// MARK: - The line

function ActionText({ action }: { action: ActivityAction }) {
  return (
    <>
      {action.isWorking ? <ActivitySpinner className={styles.spinner} /> : null}
      <SteadyText text={action.text} minimumDwell={0.4} className={styles.action} />
      {action.since ? <ActivityClock since={action.since} /> : null}
    </>
  )
}

function SummaryText({ steps }: { steps: readonly ActivityStep[] }) {
  const parts = activitySummary(steps)
  const runs = parts.flatMap((part, index) => [...(index > 0 ? [{ text: ', ' }] : []), { text: part.text, className: part.isProblem ? styles.problem : undefined }])
  return <MiddleTruncate natural text={activityText(parts)} runs={runs} className={styles.summary} />
}

/** "· 24s" beside a step that has been running for ten seconds or more. */
function ActivityClock({ since }: { since: Date }) {
  const start = since.getTime()
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    const timer = window.setInterval(() => setNow(Date.now()), 1000)
    return () => window.clearInterval(timer)
  }, [])
  const elapsed = (now - start) / 1000
  return elapsed >= 10 ? <span className={styles.clock}>· {TranscriptFormat.duration(elapsed)}</span> : null
}

// MARK: - Behind it

function Step({ step, isAlone, memory, chat }: { step: ActivityStep; isAlone: boolean; memory: ActivityMemory | null; chat: ChatState }) {
  switch (step.kind) {
    case 'assistant':
      return <ThinkingView turn={step} isAlone={isAlone} />
    case 'tools':
      return <ToolTimelineView group={step} chat={chat} memory={memory} />
    case 'approval':
      return <ResolvedLine item={step} />
    case 'notice':
      return (
        <div className={`${styles.notes} selectable`}>
          {step.detailLines.map((line, index) => (
            <span key={index}>{line}</span>
          ))}
        </div>
      )
  }
}
