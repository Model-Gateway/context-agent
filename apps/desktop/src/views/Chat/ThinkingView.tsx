// Port of apps/macos/ContextAgent/Views/Chat/ThinkingView.swift.

import { useState } from 'react'
import { DisclosureRow } from '../../components/DisclosureRow'
import { Tooltip } from '../../components/Tooltip'
import { thinkingLabel } from '../../models/activitySummary'
import type { AssistantTurn } from '../../models/transcript'
import { Icon } from '../../theme/icons'
import { ActivitySpinner } from './ActivitySpinner'
import styles from './ThinkingView.module.css'

export interface ThinkingViewProps {
  turn: AssistantTurn
  /** The only step of its activity line, which says "Thought for 4s" itself: just the text. */
  isAlone?: boolean
}

/**
 * `ThinkingView` (ThinkingView.swift): the reasoning behind an activity
 * line: a "Thought for 4s" row among the other steps that opens on a click,
 * and closes again on a click anywhere in the text.
 */
export function ThinkingView({ turn, isAlone = false }: ThinkingViewProps) {
  const [expanded, setExpanded] = useState(false)
  if (isAlone) {
    return (
      <div className={styles.alone}>
        <ReasoningText turn={turn} />
      </div>
    )
  }

  /// A drag that selected text is not a click.
  const collapseOnClick = () => {
    const selection = window.getSelection()
    if (selection && !selection.isCollapsed && selection.toString().length > 0) return
    setExpanded(false)
  }

  return (
    <DisclosureRow
      expanded={expanded}
      onToggle={setExpanded}
      label={
        <>
          <span className={styles.icon} aria-hidden="true">
            {turn.isThinking ? <ActivitySpinner /> : <Icon name="thinking" size={11.5} />}
          </span>
          <span className={styles.title}>{turn.isThinking ? 'Thinking' : thinkingLabel(turn.thinkingDuration)}</span>
        </>
      }
    >
      <Tooltip content="Click to collapse">
        <div className={styles.content} onClick={collapseOnClick}>
          <ReasoningText turn={turn} />
        </div>
      </Tooltip>
    </DisclosureRow>
  )
}

/// One text block holding the whole reasoning is laid out again on every
/// flush: while it streams only the tail is shown, once finished each
/// paragraph is its own block.
function ReasoningText({ turn }: { turn: AssistantTurn }) {
  const paragraphs = turn.isThinking ? [thinkingStreamingTail(turn.reasoning)] : thinkingParagraphs(turn.reasoning)
  return (
    <div className={styles.text}>
      {paragraphs.map((paragraph, index) => (
        <p key={index} className={`${styles.reasoning} selectable`}>
          {paragraph}
        </p>
      ))}
    </div>
  )
}

/** `ThinkingView.streamingTailLength`: characters of live reasoning shown while it streams. */
export const THINKING_STREAMING_TAIL_LENGTH = 1_500

/// `ThinkingView.streamingTail(_:)`: the last `streamingTailLength`
/// characters, starting at a line (else word) boundary and led by "…" when
/// anything was cut.
export function thinkingStreamingTail(reasoning: string): string {
  if (utf8Count(reasoning) <= THINKING_STREAMING_TAIL_LENGTH) return reasoning
  // At most two UTF-16 units per character: slice first so a long reasoning
  // is not split into characters on every flush.
  let tail = Array.from(reasoning.slice(-THINKING_STREAMING_TAIL_LENGTH * 2)).slice(-THINKING_STREAMING_TAIL_LENGTH).join('')
  const newline = tail.indexOf('\n')
  if (newline >= 0) {
    tail = tail.slice(newline + 1)
  } else {
    const space = tail.indexOf(' ')
    if (space >= 0) tail = tail.slice(space + 1)
  }
  return '…' + tail
}

/** `ThinkingView.paragraphs(_:)`: blank-line separated paragraphs, trimmed, empties dropped. */
export function thinkingParagraphs(reasoning: string): string[] {
  return reasoning
    .split('\n\n')
    .map((paragraph) => paragraph.trim())
    .filter((paragraph) => paragraph.length > 0)
}

/** `String.utf8.count` without allocating (the reasoning can run to tens of KB). */
function utf8Count(text: string): number {
  // Every UTF-16 unit is at least one UTF-8 byte: short strings need no count.
  if (text.length > THINKING_STREAMING_TAIL_LENGTH) return text.length
  let bytes = 0
  for (let i = 0; i < text.length; i += 1) {
    const code = text.charCodeAt(i)
    if (code < 0x80) bytes += 1
    else if (code < 0x800) bytes += 2
    else if (code >= 0xd800 && code <= 0xdbff) {
      bytes += 4
      i += 1
    } else bytes += 3
  }
  return bytes
}
