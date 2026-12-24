import { useEffect, useState } from 'react'
import { ContextMenu } from '../../components/ContextMenu'
import { EmptyPlaceholder } from '../../components/EmptyPlaceholder'
import { Tooltip } from '../../components/Tooltip'
import { executionStateLabel, taskStatusLabel, tokenUsageTotal, type TaskOutcome, type TaskStatus, type TokenUsage } from '../../backend/types'
import { chatStatusFinished, chatStatusProgress, type RunProgress } from '../../models/reducer'
import { TranscriptFormat } from '../../models/transcript'
import { useApp, useChatValue, useProjectValue } from '../../state/app'
import type { ChatState } from '../../state/chat'
import type { ProjectState } from '../../state/project'
import { selectedChat, selectedProject } from '../../state/selectors'
import { BackendSection, BackendSheet } from './BackendSection'
import { ChangesSection } from './ChangesSection'
import { ContextSection } from './ContextSection'
import { InspectorFormat, InspectorHeading, InspectorNote, InspectorRow, InspectorSection } from './InspectorSection'
import { ModelSection } from './ModelSection'
import styles from './RunTab.module.css'

/**
 * The Inspector Run tab (RunTab.swift): what the selected project and chat
 * are doing, in flat sections. Each section subscribes only to its own state,
 * so a token streaming into the chat redraws none of them.
 */
export function RunTab() {
  const project = useApp(selectedProject)
  const chat = useApp(selectedChat)
  const isGitRepository = useProjectValue(project, (p) => p.isGitRepository, false)
  const [showsBackend, setShowsBackend] = useState(false)
  const showBackend = () => setShowsBackend(true)
  return (
    <>
      <ContextMenu items={[{ label: 'Backend details…', icon: 'remoteHost', onSelect: showBackend }]}>
        <div className={styles.tab}>
          <BackendSection showDetails={showBackend} />
          {project ? (
            <>
              <ModelSection key={project.id} project={project} showBackend={showBackend} />
              {chat ? <ContextSection key={chat.summary.id} chat={chat} /> : null}
              {isGitRepository ? <ChangesSection key={`changes-${project.id}`} project={project} /> : null}
              {chat ? <RunSection chat={chat} project={project} /> : null}
            </>
          ) : (
            <EmptyPlaceholder icon="info" title="No project open" subtitle="Open a project to see its model, context and changes." />
          )}
        </div>
      </ContextMenu>
      <BackendSheet open={showsBackend} onClose={() => setShowsBackend(false)} />
    </>
  )
}

// MARK: - This run

/** The run in progress, or how the last one ended. */
function RunSection({ chat, project }: { chat: ChatState; project: ProjectState }) {
  const progress = useChatValue(chat, (c) => chatStatusProgress(c.status), null)
  return progress ? <ThisRun chat={chat} project={project} progress={progress} /> : <LastRun chat={chat} project={project} />
}

function ThisRun({ chat, project, progress }: { chat: ChatState; project: ProjectState; progress: RunProgress }) {
  const usage = useChatValue(chat, (c) => c.usage, null)
  const cost = useChatValue(chat, (c) => c.costUsd, null)
  const approval = useChatValue(chat, (c) => c.pendingApproval?.summary ?? null, null)
  const asks = useChatValue(chat, (c) => c.pendingQuestion !== null, false)
  const stopping = useChatValue(chat, (c) => c.cancelRequested, false)
  const [state, tint] = stopping
    ? ['Stopping…', 'var(--text-secondary)']
    : approval !== null
      ? ['Waiting for approval', 'var(--warning)']
      : asks
        ? ['Waiting for an answer', 'var(--warning)']
        : ['Running', 'var(--accent)']
  return (
    <InspectorSection isLast>
      <InspectorHeading title="This run">
        <Tooltip content={executionStateLabel(progress.state)}>
          <span style={{ color: tint }}>{state}</span>
        </Tooltip>
      </InspectorHeading>
      <InspectorRow label="Time" value={<Elapsed startedAt={progress.startedAt.getTime()} />} />
      <InspectorRow label="Steps" value={progress.step} />
      <RunningToolCallsRow chat={chat} />
      <UsageRows usage={usage} cost={cost} />
      <ChatModelRow chat={chat} project={project} />
      {approval !== null ? <InspectorNote tint="var(--warning)">{approval}</InspectorNote> : null}
      <ErrorNote chat={chat} />
    </InspectorSection>
  )
}

function LastRun({ chat, project }: { chat: ChatState; project: ProjectState }) {
  const outcome = useChatValue(chat, lastOutcome, null)
  const finished = useChatValue(chat, (c) => chatStatusFinished(c.status), null)
  const usage = useChatValue(chat, (c) => c.usage, null)
  const cost = useChatValue(chat, (c) => c.costUsd, null)
  const failed = useChatValue(chat, (c) => c.lastError !== null, false)
  const status = finished ?? outcome?.status ?? null
  if (status === null && !failed) return null
  return (
    <InspectorSection isLast>
      <InspectorHeading title="Last run">{status !== null ? <span style={{ color: statusTint(status) }}>{taskStatusLabel(status)}</span> : null}</InspectorHeading>
      {status !== null ? (
        <>
          {outcome ? (
            <>
              <InspectorRow label="Time" value={TranscriptFormat.durationMs(outcome.duration_ms)} />
              <InspectorRow label="Steps" value={outcome.steps} help={InspectorFormat.count(outcome.model_calls, 'model call')} />
              <InspectorRow label="Tool calls" value={outcome.tool_calls} />
              <UsageRows usage={outcome.usage} cost={outcome.cost_usd ?? null} />
              {outcome.modified_files.length > 0 ? <InspectorRow label="Files changed" value={outcome.modified_files.length} /> : null}
            </>
          ) : (
            <UsageRows usage={usage} cost={cost} />
          )}
          <ChatModelRow chat={chat} project={project} />
        </>
      ) : null}
      <ErrorNote chat={chat} />
    </InspectorSection>
  )
}

/** The run's clock: only this text ticks, not the pane. */
function Elapsed({ startedAt }: { startedAt: number }) {
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    setNow(Date.now())
    const timer = window.setInterval(() => setNow(Date.now()), 1000)
    return () => window.clearInterval(timer)
  }, [startedAt])
  return TranscriptFormat.duration(Math.max(0, (now - startedAt) / 1000))
}

/** Apart from its section because it follows every tool call of the run. */
function RunningToolCallsRow({ chat }: { chat: ChatState }) {
  const count = useChatValue(chat, runningToolCalls, 0)
  return <InspectorRow label="Tool calls" value={count} />
}

function UsageRows({ usage, cost }: { usage: TokenUsage | null; cost: number | null }) {
  return (
    <>
      {usage ? <InspectorRow label="Tokens" value={InspectorFormat.tokens(tokenUsageTotal(usage))} help={usageSplit(usage)} /> : null}
      {cost !== null ? <InspectorRow label="Cost" value={TranscriptFormat.cost(cost)} /> : null}
    </>
  )
}

/** Only when the chat runs on another model than the one shown above. */
function ChatModelRow({ chat, project }: { chat: ChatState; project: ProjectState }) {
  const model = useChatValue(chat, (c) => c.summary.model, '')
  const projectModel = useProjectValue(project, (p) => p.info.model, '')
  const name = useApp((state) => state.modelDisplayName(model))
  if (model.length === 0 || model === projectModel) return null
  return <InspectorRow label="Model" value={name} help="This chat started on another model than the project uses now" />
}

function ErrorNote({ chat }: { chat: ChatState }) {
  const error = useChatValue(chat, (c) => c.lastError, null)
  return error !== null ? <InspectorNote tint="var(--danger)">{error}</InspectorNote> : null
}

/** "38K in, 4.1K out, 9K cached" */
function usageSplit(usage: TokenUsage): string {
  const parts = [`${InspectorFormat.tokens(usage.prompt_tokens)} in`, `${InspectorFormat.tokens(usage.completion_tokens)} out`]
  const cached = usage.cached_prompt_tokens ?? 0
  if (cached > 0) parts.push(`${InspectorFormat.tokens(cached)} cached`)
  return parts.join(', ')
}

function statusTint(status: TaskStatus): string {
  switch (status) {
    case 'completed':
    case 'cancelled':
      return 'var(--text-secondary)'
    case 'blocked':
      return 'var(--warning)'
    case 'failed':
      return 'var(--danger)'
  }
}

/** The outcome of the last message's run; null when that run left none. */
function lastOutcome(chat: ChatState): TaskOutcome | null {
  const items = chat.transcript.items
  for (let index = items.length - 1; index >= 0; index -= 1) {
    const item = items[index]
    if (item?.kind === 'outcome') return item.outcome
    if (item?.kind === 'user' && !item.isSteering && !item.isRuntime) return null
  }
  return null
}

function runningToolCalls(chat: ChatState): number {
  let count = chat.liveTools?.calls.length ?? 0
  for (const agent of chat.liveAgents?.agents ?? []) count += agent.calls.length
  const items = chat.transcript.items
  for (let index = items.length - 1; index >= 0; index -= 1) {
    const item = items[index]
    if (item?.kind === 'tools') count += item.calls.length
    else if (item?.kind === 'agents') for (const agent of item.agents) count += agent.calls.length
    else if (item?.kind === 'user' && !item.isSteering && !item.isRuntime) break
  }
  return count
}
