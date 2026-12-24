// `ReportResponsePopover` of
// apps/macos/ContextAgent/Views/Chat/TranscriptItemViews.swift, and the menu
// entry that opens it.

import { useCallback, useState, type RefObject } from 'react'
import { RESPONSE_REPORT_REASONS, type ResponseReportReason } from '../../backend/types'
import { AppButton } from '../../components/AppButton'
import type { MenuItem } from '../../components/Menu'
import { Popover } from '../../components/Popover'
import { assistantTurnReportKey, type AssistantTurn } from '../../models/transcript'
import { reportResponse, useGateway, useGatewayRoutingActive } from '../../state/gateway'
import { RadioGroup } from '../Settings/SettingsControls'
import styles from './ReportResponse.module.css'

export interface Report {
  /** "Report response…"; null when this reply cannot be reported. */
  entry: MenuItem | null
  isOpen: boolean
  close: () => void
}

/** Whether `turn`, a finished reply that went through ModelGateway, can be reported; `projectId` null hides it. */
export function useReport(turn: AssistantTurn | null, projectId: string | null): Report {
  const routed = useGatewayRoutingActive()
  const reported = useGateway((state) => turn !== null && state.reportedResponses.has(assistantTurnReportKey(turn)))
  const [isOpen, setOpen] = useState(false)
  const close = useCallback(() => setOpen(false), [])
  const offered = routed && projectId !== null && turn !== null && turn.taskId !== null && !turn.isStreaming && turn.text.length > 0
  if (!offered) return { entry: null, isOpen: false, close }
  const entry: MenuItem = reported
    ? { label: 'Response reported', icon: 'reported', disabled: true, onSelect: () => undefined }
    : { label: 'Report response…', icon: 'report', onSelect: () => setOpen(true) }
  return { entry, isOpen, close }
}

export interface ReportResponsePopoverProps {
  report: Report
  turn: AssistantTurn | null
  projectId: string | null
  anchorRef: RefObject<HTMLElement | null>
}

/**
 * Why the response was bad and an optional note. Send files it with
 * `gateway/report`, which counts it against the provider that served the
 * message, and closes on success.
 */
export function ReportResponsePopover({ report, turn, projectId, anchorRef }: ReportResponsePopoverProps) {
  if (turn === null || projectId === null) return null
  return (
    <Popover open={report.isOpen} onClose={report.close} anchorRef={anchorRef} placement="above" align="start" width={320} padded role="dialog" aria-label="Report response">
      <ReportForm turn={turn} projectId={projectId} onClose={report.close} />
    </Popover>
  )
}

function ReportForm({ turn, projectId, onClose }: { turn: AssistantTurn; projectId: string; onClose: () => void }) {
  const [reason, setReason] = useState<ResponseReportReason>('incorrect')
  const [comment, setComment] = useState('')
  const [sending, setSending] = useState(false)
  const send = async () => {
    setSending(true)
    const filed = await reportResponse(projectId, turn, reason, comment.trim().slice(0, 1000))
    setSending(false)
    if (filed) onClose()
  }
  return (
    <div className={styles.panel}>
      <div className={styles.header}>
        <span className={styles.title}>Report response</span>
        <span className={styles.subtitle}>Covers the whole exchange since your last message. ModelGateway counts it against the provider that served this reply.</span>
      </div>
      <RadioGroup value={reason} options={RESPONSE_REPORT_REASONS} onChange={setReason} aria-label="Reason" />
      <textarea
        className={styles.comment}
        rows={3}
        value={comment}
        placeholder="What went wrong? (optional)"
        onChange={(event) => setComment(event.target.value)}
        maxLength={1000}
      />
      <div className={styles.buttons}>
        <AppButton height={28} onClick={onClose}>
          Cancel
        </AppButton>
        <AppButton kind="primary" height={28} disabled={sending} onClick={() => void send()}>
          {sending ? 'Sending…' : 'Send report'}
        </AppButton>
      </div>
    </div>
  )
}
