// Port of apps/macos/ContextAgent/Views/Chat/OutcomeCardView.swift.

import { useEffect, useRef, useState } from 'react'
import { taskStatusLabel, tokenUsageTotal, type TaskOutcome, type ValidationRecord } from '../../backend/types'
import { BareButton, type BareButtonProps } from '../../components/AppButton'
import { copyText } from '../../components/clipboard'
import { Fade } from '../../components/Fade'
import { MenuButton, type MenuItems } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { Tooltip } from '../../components/Tooltip'
import { MarkdownView } from '../../markdown/MarkdownView'
import { useModelsDevVersion } from '../../models/modelsDev'
import { abbreviate } from '../../models/toolMetadata'
import { TranscriptFormat, userTurnIsRewindable, type OutcomeItem } from '../../models/transcript'
import type { RunContext } from '../../models/transcriptLayout'
import { useApp, useChatValue } from '../../state/app'
import type { ChatState } from '../../state/chat'
import { useCanRewind } from '../../state/selectors'
import { Icon, type IconName } from '../../theme/icons'
import { ChangesCardView } from './ChangesCardView'
import { ReportResponsePopover, useReport } from './ReportResponse'
import { runInTerminal, TranscriptPlainText, useFileReferences } from './TranscriptItemViews'
import styles from './OutcomeCardView.module.css'

export interface OutcomeCardViewProps {
  item: OutcomeItem
  chat: ChatState
  run: RunContext | null
  /** The chat's last run, and nothing is running: it can be retried and its reply reported. */
  isLatest: boolean
}

/**
 * `OutcomeCardView` of the macOS app: the end of a run, under its last
 * reply: how it ended when it did not complete, the summary (left out when
 * it repeats that reply), the files it changed, what it left open, its
 * checks, and the footer: Copy, Retry, "Opus 5.6 · 42s · 19.6k tokens" and
 * "…" for the rest.
 */
export function OutcomeCardView({ item, chat, run, isLatest }: OutcomeCardViewProps) {
  const outcome = item.outcome
  const summary = outcome.summary.trim()
  const files = useFileReferences()
  const canRunCommands = useApp((state) => state.selectedProjectId !== null)
  return (
    <div className={styles.outcome} role="group" aria-label={`Task ${taskStatusLabel(outcome.status).toLowerCase()}`}>
      {outcome.status !== 'completed' ? <Ending status={outcome.status} /> : null}
      {summary.length > 0 && !item.summaryRepeatsReply ? <MarkdownView markdown={summary} files={files} onRunCommand={canRunCommands ? runInTerminal : undefined} /> : null}
      {outcome.modified_files.length > 0 ? <ChangesCardView paths={outcome.modified_files} run={run} chat={chat} /> : null}
      {outcome.unresolved.length > 0 ? (
        <div className={styles.unresolved}>
          <div className={styles.heading}>
            <Icon name="warning" size={11.5} style={{ color: 'var(--warning)' }} />
            <span>Still open</span>
          </div>
          <ul className={styles.bullets}>
            {outcome.unresolved.map((line, index) => (
              <li key={index} className={styles.bullet}>
                <span aria-hidden="true">•</span>
                <span className="selectable">{line}</span>
              </li>
            ))}
          </ul>
        </div>
      ) : null}
      {outcome.validation.length > 0 ? <Checks records={outcome.validation} /> : null}
      {/* After a failure the row below offers Retry. */}
      <Footer item={item} chat={chat} run={run} offersRetry={isLatest && outcome.status === 'completed'} reportProject={isLatest ? chat.projectId : null} />
    </div>
  )
}

const ENDINGS: Record<Exclude<TaskOutcome['status'], 'completed'>, { icon: IconName; text: string; tint: string }> = {
  cancelled: { icon: 'stopped', text: 'Stopped', tint: 'var(--text-tertiary)' },
  failed: { icon: 'failed', text: 'Failed', tint: 'var(--danger)' },
  blocked: { icon: 'approval', text: 'Waiting for you', tint: 'var(--warning)' },
}

function Ending({ status }: { status: Exclude<TaskOutcome['status'], 'completed'> }) {
  const { icon, text, tint } = ENDINGS[status]
  return (
    <div className={styles.heading}>
      <Icon name={icon} size={11.5} style={{ color: tint }} />
      <span>{text}</span>
    </div>
  )
}

// MARK: - Checks

/** "Checked with cargo test, passed ›": the commands the run validated its work with; open, how each one ended. */
function Checks({ records }: { records: readonly ValidationRecord[] }) {
  const [isExpanded, setExpanded] = useState(false)
  const failed = records.filter((record) => !record.passed).length
  const only = records.length === 1 ? records[0] : undefined
  const verdict = failed === 0 ? 'passed' : only ? 'failed' : `${failed} failed`
  const lead = `Checked with ${only ? abbreviate(only.command, 60) : `${records.length} commands`}, `
  return (
    <div className={styles.checks}>
      <button type="button" className={[styles.checksLine, isExpanded ? styles.expanded : ''].filter(Boolean).join(' ')} aria-expanded={isExpanded} onClick={() => setExpanded(!isExpanded)}>
        <MiddleTruncate natural text={lead + verdict} runs={[{ text: lead }, { text: verdict, className: failed > 0 ? styles.failed : undefined }]} />
        <Icon name="chevronRight" size={10.5} className={styles.chevron} />
      </button>
      <Fade show={isExpanded}>
        <div className={styles.records}>
          {records.map((record, index) => (
            <div key={index} className={styles.record}>
              <Icon
                name={record.passed ? 'check' : 'failed'}
                size={11.5}
                className={styles.recordIcon}
                style={{ color: record.passed ? 'var(--success)' : 'var(--danger)' }}
                aria-label={record.passed ? 'Passed' : 'Failed'}
              />
              <span className={`${styles.recordText} selectable`}>
                <span className={styles.command}>{record.command}</span>
                {record.summary.length > 0 ? <span className={styles.caption}>{record.summary}</span> : null}
              </span>
              <span className={styles.caption}>{TranscriptFormat.durationMs(record.duration_ms)}</span>
            </div>
          ))}
        </div>
      </Fade>
    </div>
  )
}

// MARK: - Footer

const COPIED_MS = 1200

interface FooterProps {
  item: OutcomeItem
  chat: ChatState
  run: RunContext | null
  offersRetry: boolean
  /** Null hides Report. */
  reportProject: string | null
}

function Footer({ item, chat, run, offersRetry, reportProject }: FooterProps) {
  const outcome = item.outcome
  const reply = run?.reply ?? null
  const prompt = run?.prompt ?? null
  // What Copy copies: the reply, else the summary shown in its place.
  const text = reply?.text ?? outcome.summary
  const canRewind = useCanRewind(chat)
  const report = useReport(reply, reportProject)
  const moreRef = useRef<HTMLSpanElement>(null)
  const [copied, setCopied] = useState(false)
  useEffect(() => {
    if (!copied) return
    const timer = window.setTimeout(() => setCopied(false), COPIED_MS)
    return () => window.clearTimeout(timer)
  }, [copied])

  const finished = `Finished ${absoluteDate(item.date)}`
  const facts = useFacts(outcome, chat)
  const hasIcons = text.length > 0 || offersRetry

  const menu = (): MenuItems => [
    { type: 'header', label: finished },
    { type: 'header', label: workDone(outcome) },
    { type: 'separator' },
    reply && { label: 'Copy as plain text', icon: 'file', onSelect: () => useApp.getState().copyToPasteboard(TranscriptPlainText.strip(reply.text)) },
    prompt && { label: 'Undo this turn…', icon: 'undo', disabled: !userTurnIsRewindable(prompt) || !canRewind, onSelect: () => useApp.getState().undo(prompt, chat) },
    report.entry,
  ]

  return (
    <div className={[styles.footer, hasIcons ? styles.withIcons : ''].filter(Boolean).join(' ')}>
      {text.length > 0 ? (
        <FooterButton
          icon={copied ? 'copied' : 'copy'}
          label="Copy as Markdown"
          className={copied ? styles.copied : undefined}
          onClick={() => {
            void copyText(text)
            setCopied(true)
          }}
        />
      ) : null}
      {offersRetry ? <FooterButton icon="refresh" label="Retry" help="Send the last message again" onClick={() => void useApp.getState().retry(chat)} /> : null}
      <Tooltip content={finished}>
        <span className={styles.facts}>{facts}</span>
      </Tooltip>
      <span ref={moreRef} className={styles.more}>
        <MenuButton items={menu} placement="above" minWidth={280} aria-label="More about this reply" className={styles.icon}>
          <Icon name="more" size={11.5} />
        </MenuButton>
      </span>
      <ReportResponsePopover report={report} turn={reply} projectId={reportProject} anchorRef={moreRef} />
    </div>
  )
}

function FooterButton({ icon, label, help = label, className, ...rest }: BareButtonProps & { icon: IconName; label: string; help?: string }) {
  return (
    <Tooltip content={help}>
      <BareButton {...rest} aria-label={label} className={[styles.icon, className ?? ''].filter(Boolean).join(' ')}>
        <Icon name={icon} size={11.5} />
      </BareButton>
    </Tooltip>
  )
}

/// "Opus 5.6 · 42s · 19.6k tokens"; the model only while the app knows which
/// one ran (the history does not say).
function useFacts(outcome: TaskOutcome, chat: ChatState): string {
  useModelsDevVersion()
  const model = useChatValue(chat, (c) => c.runModels[outcome.task_id] ?? '', '')
  // `modelDisplayName` names models after the configured endpoint's catalogue.
  useApp((state) => state.config?.model.base_url ?? '')
  const parts: string[] = []
  if (model.length > 0) parts.push(useApp.getState().modelDisplayName(model))
  parts.push(TranscriptFormat.durationMs(outcome.duration_ms))
  const tokens = tokenUsageTotal(outcome.usage)
  if (tokens > 0) parts.push(`${TranscriptFormat.tokens(tokens)} tokens`)
  return parts.join(' · ')
}

/** "12 steps · 6 model calls · 18 tool calls · $0.12" */
function workDone(outcome: TaskOutcome): string {
  const count = (value: number, name: string) => `${value} ${name}${value === 1 ? '' : 's'}`
  const parts = [count(outcome.steps, 'step'), count(outcome.model_calls, 'model call'), count(outcome.tool_calls, 'tool call')]
  if (outcome.cost_usd != null) parts.push(TranscriptFormat.cost(outcome.cost_usd))
  return parts.join(' · ')
}

const DATE_FORMAT = new Intl.DateTimeFormat(undefined, { month: 'short', day: 'numeric', year: 'numeric' })
const TIME_FORMAT = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' })

/** `date.formatted(date: .abbreviated, time: .shortened)`: "Oct 25, 2026 at 3:42 PM". */
function absoluteDate(date: Date): string {
  return `${DATE_FORMAT.format(date)} at ${TIME_FORMAT.format(date)}`
}
