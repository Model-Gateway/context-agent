// Port of apps/macos/ContextAgent/Views/Chat/ApprovalCardView.swift.

import { useMemo } from 'react'
import { AppButton } from '../../components/AppButton'
import { Chip } from '../../components/Chip'
import { capLines, LineList } from '../../components/LineList'
import { Tooltip } from '../../components/Tooltip'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { isDiscountDrop, riskLevelLabel, type ApprovalDecision, type ApprovalRequest, type RiskLevel } from '../../backend/types'
import { lineHighlighter, type Language } from '../../markdown/highlighter'
import { approvalResolvedText } from '../../models/activitySummary'
import { toolInfo } from '../../models/toolMetadata'
import { approvalIsPending, type ApprovalItem } from '../../models/transcript'
import { useApp, useChatValue } from '../../state/app'
import type { ChatState } from '../../state/chat'
import { Icon } from '../../theme/icons'
import { ActivitySpinner } from './ActivitySpinner'
import { useIsCompactChat } from './compactChat'
import { QuietButton } from './QuietButton'
import styles from './ApprovalCardView.module.css'

export interface ApprovalCardViewProps {
  item: ApprovalItem
  chat: ChatState
}

/**
 * `ApprovalCardView` of the macOS app. A pending approval is a card like
 * the input box with the tool, a risk chip, the one-line summary, the
 * details in a code block (max 240 px), the policy's reason and the
 * right-aligned *Deny* · *Approve for session* · *Approve* (a lower-discount
 * question offers *Cancel* · *Always continue* · *Continue*). While
 * `approval/respond` is in flight a spinner reads "Sending…"; a failure
 * renders inline. Once answered it is one step of the activity line around
 * it (`ResolvedLine`).
 *
 * No keyboard handling lives here: state/keys.ts owns mod+Enter / mod+Backspace
 * and routes them through `primaryAction()` / `denyPendingApproval()`.
 */
export function ApprovalCardView({ item, chat }: ApprovalCardViewProps) {
  return approvalIsPending(item) ? <PendingCard request={item.request} chat={chat} /> : <ResolvedLine item={item} />
}

// MARK: - Pending

function PendingCard({ request, chat }: { request: ApprovalRequest; chat: ChatState }) {
  const inFlight = useChatValue(chat, (c) => c.approvalInFlight, false)
  const error = useChatValue(chat, (c) => c.approvalError, null)
  const compact = useIsCompactChat()
  const meta = toolInfo(request.tool)
  const discountDrop = isDiscountDrop(request)
  const summary = request.summary.trim()
  const details = request.details.trim()
  const reason = request.reason.trim()

  const respond = (decision: ApprovalDecision) => {
    if (chat.approvalInFlight) return
    void useApp.getState().respond(request.id, chat, decision)
  }

  return (
    <div className={`chat-card-raised ${styles.card}`} role="group" aria-label={`Approval needed: ${summary}`}>
      <div className={styles.header}>
        <Icon name="approval" size={13} className={styles.headerIcon} />
        <span className={styles.title}>{discountDrop ? 'Lower discount' : 'Approval needed'}</span>
        <span className={styles.spacer} />
        {/* The summary below names the action too. */}
        {compact ? null : <Chip icon={meta.icon}>{meta.label}</Chip>}
        <Chip variant="tinted" tint={riskTint(request.risk)}>
          {capitalised(riskLevelLabel(request.risk))}
        </Chip>
      </div>

      {summary.length > 0 ? <p className={`${styles.summary} selectable`}>{summary}</p> : null}

      {details.length > 0 ? <DetailsBlock text={details} language={detailsLanguage(request.tool, details)} /> : null}

      {reason.length > 0 ? <p className={`${styles.reason} selectable`}>{reason}</p> : null}

      {error !== null && error.length > 0 ? (
        <div className={styles.error} role="alert" aria-label={`Error: could not send the decision. ${error}`}>
          <Icon name="warning" size={12} className={styles.errorIcon} />
          <span className="selectable">Could not send the decision: {error}</span>
        </div>
      ) : null}

      <div className={styles.buttons}>
        <span className={styles.spacer} />
        {inFlight ? (
          <span className={styles.sending}>
            <ActivitySpinner />
            <span className={styles.sendingLabel}>Sending…</span>
          </span>
        ) : null}
        {discountDrop ? (
          <>
            <Tooltip content="Stop this task" shortcut="mod+Backspace">
              <QuietButton disabled={inFlight} onClick={() => respond('deny')}>
                Cancel
              </QuietButton>
            </Tooltip>
            <Tooltip content="Continue, and stop asking (Settings → Spending)">
              <AppButton height={28} disabled={inFlight} onClick={() => respond('approve_for_session')}>
                Always continue
              </AppButton>
            </Tooltip>
            <Tooltip content="Use the less discounted providers for the rest of this task" shortcut="mod+Enter">
              <AppButton kind="primary" height={28} disabled={inFlight} onClick={() => respond('approve')}>
                Continue
              </AppButton>
            </Tooltip>
          </>
        ) : (
          <>
            <Tooltip content="Do not run this action" shortcut="mod+Backspace">
              <QuietButton disabled={inFlight} onClick={() => respond('deny')}>
                Deny
              </QuietButton>
            </Tooltip>
            <Tooltip content="Approve this and identical actions for the rest of the session">
              <AppButton height={28} disabled={inFlight} onClick={() => respond('approve_for_session')}>
                Approve for session
              </AppButton>
            </Tooltip>
            <Tooltip content="Run this action once" shortcut="mod+Enter">
              <AppButton kind="primary" height={28} disabled={inFlight} onClick={() => respond('approve')}>
                Approve
              </AppButton>
            </Tooltip>
          </>
        )}
      </div>
    </div>
  )
}

// MARK: - Resolved

/** "Approved · run: cargo test", a row among an activity's steps. */
export function ResolvedLine({ item }: { item: ApprovalItem }) {
  const text = approvalResolvedText(item)
  const denied = item.decision === 'deny'
  return (
    <Tooltip content={item.request.details.trim() || text}>
      <div className={styles.resolved} role="note" aria-label={text}>
        <span className={styles.resolvedIcon} style={{ color: denied ? 'var(--danger)' : 'var(--text-tertiary)' }} aria-hidden="true">
          <Icon name={denied ? 'failed' : 'check'} size={11.5} />
        </span>
        <MiddleTruncate text={text} className={`${styles.resolvedText} selectable`} />
      </div>
    </Tooltip>
  )
}

// MARK: - Helpers

function capitalised(text: string): string {
  return text.slice(0, 1).toUpperCase() + text.slice(1)
}

function riskTint(risk: RiskLevel): string {
  switch (risk) {
    case 'read_only':
      return 'var(--text-secondary)'
    case 'write':
      return 'var(--warning)'
    case 'execute':
      return 'var(--warning)'
    case 'network':
      return 'var(--accent)'
    case 'destructive':
      return 'var(--danger)'
  }
}

function detailsLanguage(tool: string, details: string): Language {
  switch (tool) {
    case 'execute_command':
    case 'run_validation':
      return 'shell'
    case 'apply_patch':
    case 'git_diff':
      return 'diff'
    default:
      if (details.startsWith('diff --git') || details.startsWith('@@') || details.startsWith('--- ')) return 'diff'
      if (details.startsWith('{') || details.startsWith('[')) return 'json'
      return 'plain'
  }
}

// MARK: - Details block

/** `DetailsBlock.maxHeight` and the line count above which the block scrolls inside the card. */
const DETAILS_MAX_LINES = 200
const DETAILS_MAX_BYTES = 16_384
const DETAILS_INLINE_LINE_LIMIT = 13

/**
 * The request's details (command text or patch preview) on
 * `codeBackground`, growing with the text up to 240 px and scrolling
 * beyond that (only then: a nested scroller captures the transcript's wheel).
 */
function DetailsBlock({ text, language }: { text: string; language: Language }) {
  const lineCount = useMemo(() => capLines(text, DETAILS_MAX_LINES, DETAILS_MAX_BYTES).lines.length, [text])
  const highlight = lineHighlighter(language)
  const list = (
    <LineList
      text={text}
      maxLines={DETAILS_MAX_LINES}
      maxBytes={DETAILS_MAX_BYTES}
      highlight={highlight}
      cacheKey={highlight ? language : undefined}
      className={styles.detailsList}
    />
  )
  return (
    <div className={[styles.details, lineCount > DETAILS_INLINE_LINE_LIMIT ? styles.detailsScrolling : ''].filter(Boolean).join(' ')} aria-label="Details">
      {list}
    </div>
  )
}
