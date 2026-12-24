import { useState } from 'react'
import type { ContextStats, ToolGroupStats } from '../../backend/types'
import { BareButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { Tooltip } from '../../components/Tooltip'
import { chatStatusIsRunning } from '../../models/reducer'
import { useApp, useChatValue } from '../../state/app'
import type { ChatState } from '../../state/chat'
import { Icon } from '../../theme/icons'
import { InspectorFormat, InspectorHeading, InspectorMenu, InspectorNote, InspectorSection } from './InspectorSection'
import { MiddleText } from './MiddleText'
import { cx } from './inspectorShared'
import styles from './ContextSection.module.css'

/**
 * What the chat's last prompt was made of (ContextSection.swift), as one
 * stacked bar over the model's window with a row per part. Hovering a row
 * lights its part of the bar; tooltips have the finer print. "…" compacts the
 * chat now.
 */
export function ContextSection({ chat }: { chat: ChatState }) {
  const stats = useChatValue(chat, (c) => c.contextStats, null)
  const running = useChatValue(chat, (c) => chatStatusIsRunning(c.status), false)
  if (!stats) {
    return (
      <InspectorSection>
        <InspectorHeading title="Context" />
        <InspectorNote>{running ? 'Waiting for the first step…' : 'Shows what fills the model’s context once the chat runs.'}</InspectorNote>
      </InspectorSection>
    )
  }
  return <ContextParts chat={chat} stats={stats} />
}

function ContextParts({ chat, stats }: { chat: ChatState; stats: ContextStats }) {
  const [hovered, setHovered] = useState<string | null>(null)
  const [serversExpanded, setServersExpanded] = useState(false)
  const layout = contextLayout(stats)
  const row = (slice: ContextSlice) => (
    <LegendRow
      key={slice.id}
      slice={slice}
      window={layout.window}
      onHover={(inside) => setHovered((current) => (inside ? slice.id : current === slice.id ? null : current))}
      expanded={slice.id === 'mcp' ? serversExpanded : undefined}
    />
  )
  return (
    <InspectorSection>
      <ContextHeading chat={chat} stats={stats} layout={layout} />
      <div className={styles.bar} aria-hidden="true">
        {layout.slices.map((slice) => (
          <span
            key={slice.id}
            className={cx(styles.slice, hovered !== null && hovered !== slice.id && styles.dimmed)}
            style={{ width: `max(2px, ${(slice.tokens / layout.window) * 100}% - 1px)`, background: slice.color }}
          />
        ))}
      </div>
      {layout.slices.map((slice) =>
        slice.id === 'mcp' ? (
          <div key={slice.id} className={styles.servers}>
            <BareButton className={styles.serversToggle} aria-expanded={serversExpanded} onClick={() => setServersExpanded((open) => !open)}>
              {row(slice)}
            </BareButton>
            {serversExpanded ? layout.servers.map((group) => <ServerRow key={group.server} group={group} />) : null}
          </div>
        ) : (
          row(slice)
        ),
      )}
      {stats.compacted ? <InspectorNote>Older messages were summarized to save space.</InspectorNote> : null}
    </InspectorSection>
  )
}

/** "Context ······ 24K of 1M  …" */
function ContextHeading({ chat, stats, layout }: { chat: ChatState; stats: ContextStats; layout: ContextLayout }) {
  const compacting = useChatValue(chat, (c) => c.compacting, false)
  const used = stats.estimated_prompt_tokens
  const percent = layout.window > 0 ? Math.round((used / layout.window) * 100) : 0
  const size = `${InspectorFormat.tokens(used)} of ${InspectorFormat.tokens(stats.context_window)}`
  return (
    <InspectorHeading title="Context">
      {compacting ? (
        <span className={styles.compacting} role="img" aria-label="Compacting">
          <BrailleSpinner size={11} tint="var(--text-secondary)" />
        </span>
      ) : null}
      <Tooltip
        content={`${percent}% used, ${InspectorFormat.tokens(Math.max(0, layout.window - used))} free. Older messages are summarized by themselves at ${InspectorFormat.tokens(layout.compactsAt)}.`}
      >
        <span style={used >= layout.compactsAt ? { color: 'var(--warning)' } : undefined}>{size}</span>
      </Tooltip>
      <InspectorMenu
        label="Context options"
        items={() => [
          {
            label: compacting ? 'Compacting…' : 'Compact conversation',
            icon: 'compact',
            disabled: compacting || !useApp.getState().canRewind(chat),
            onSelect: () => void useApp.getState().compact(chat),
          },
        ]}
      />
    </InspectorHeading>
  )
}

interface LegendRowProps {
  slice: ContextSlice
  window: number
  onHover: (inside: boolean) => void
  /** Set on the row that opens: shows its chevron. */
  expanded?: boolean
}

function LegendRow({ slice, window, onHover, expanded }: LegendRowProps) {
  const share = `${contextPercent(slice.tokens, window)} of the context`
  const detail = slice.detail === undefined ? share : `${slice.detail}, ${share}`
  const tokens = InspectorFormat.tokens(slice.tokens)
  return (
    <Tooltip content={detail}>
      <span className={styles.legend} role="text" aria-label={`${slice.label}: ${tokens} tokens, ${detail}`} onPointerEnter={() => onHover(true)} onPointerLeave={() => onHover(false)}>
        <span className={styles.swatch} style={{ background: slice.color }} />
        <span className={styles.legendLabel}>{slice.label}</span>
        {expanded !== undefined ? <Icon name="chevronRight" size={9} className={cx(styles.chevron, expanded && styles.chevronOpen)} /> : null}
        <span className={styles.legendTokens}>{tokens}</span>
      </span>
    </Tooltip>
  )
}

function ServerRow({ group }: { group: ToolGroupStats }) {
  return (
    <Tooltip content={InspectorFormat.count(group.tools, 'tool')}>
      <div className={styles.server}>
        <MiddleText text={group.server ?? ''} grow />
        <span className={styles.serverTokens}>{InspectorFormat.tokens(group.tokens)}</span>
      </div>
    </Tooltip>
  )
}

/** 19.4%, <0.1% for a sliver, 0% for nothing. */
function contextPercent(tokens: number, window: number): string {
  if (window <= 0 || tokens <= 0) return '0%'
  const value = (tokens / window) * 100
  return value < 0.1 ? '<0.1%' : `${value.toFixed(1)}%`
}

// MARK: - Layout

interface ContextSlice {
  id: string
  label: string
  detail?: string
  tokens: number
  color: string
}

interface ContextLayout {
  window: number
  slices: ContextSlice[]
  servers: ToolGroupStats[]
  /// The prompt size at which ctx compacts the chat by itself; its default
  /// (75 %) when ctx predates reporting it.
  compactsAt: number
}

/** `ContextStats` laid out on the window: the prompt's parts in legend order. */
function contextLayout(stats: ContextStats): ContextLayout {
  const count = InspectorFormat.count
  const servers = stats.tool_groups.filter((group) => group.server !== null)
  const memory: ContextSlice = { id: 'memory', label: 'Memory', detail: count(stats.memory_records, 'record'), tokens: stats.memory_tokens, color: 'var(--context-memory)' }
  const slices: ContextSlice[] = [
    { id: 'conversation', label: 'Conversation', detail: count(stats.conversation_messages, 'message'), tokens: stats.conversation_tokens, color: 'var(--context-conversation)' },
    {
      id: 'repository',
      label: 'Repository',
      detail: `${count(stats.repository_snippets, 'snippet')}, at most ${InspectorFormat.tokens(stats.retrieval_budget_tokens)}`,
      tokens: stats.repository_tokens,
      color: 'var(--context-repository)',
    },
  ]
  let accounted = stats.conversation_tokens + stats.repository_tokens + stats.memory_tokens + stats.stable_prefix_tokens
  if (stats.system_prompt_tokens > 0 || stats.tool_tokens > 0) {
    const mcpTokens = servers.reduce((sum, group) => sum + group.tokens, 0)
    const builtin = stats.tool_groups.find((group) => group.server === null)
    slices.push(
      { id: 'tools', label: 'Tools', detail: builtin ? count(builtin.tools, 'tool') : undefined, tokens: stats.tool_tokens - mcpTokens, color: 'var(--context-tools)' },
      { id: 'mcp', label: 'MCP tools', detail: count(servers.length, 'server'), tokens: mcpTokens, color: 'var(--context-mcp)' },
      { id: 'system', label: 'System prompt', tokens: stats.system_prompt_tokens, color: 'var(--context-system)' },
      { id: 'instructions', label: 'Instructions', tokens: stats.instructions_tokens, color: 'var(--ultra)' },
      memory,
    )
    accounted += stats.instructions_tokens
  } else {
    // Events from before ctx split the stable prefix.
    slices.push({ id: 'system', label: 'System prompt and tools', tokens: stats.stable_prefix_tokens, color: 'var(--context-system)' }, memory)
  }
  // Retrieval summary, checkpoint and runtime notes around the snippets.
  slices.push({ id: 'other', label: 'Summaries and notes', tokens: stats.estimated_prompt_tokens - accounted, color: 'var(--context-other)' })
  return {
    window: Math.max(stats.context_window, stats.estimated_prompt_tokens),
    slices: slices.filter((slice) => slice.tokens > 0),
    servers,
    compactsAt: stats.compaction_threshold_tokens > 0 ? stats.compaction_threshold_tokens : Math.floor((stats.context_window * 3) / 4),
  }
}
