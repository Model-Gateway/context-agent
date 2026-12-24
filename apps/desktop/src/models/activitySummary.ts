// Port of apps/macos/ContextAgent/Views/Chat/ActivitySummary.swift: the one
// line a stretch of work comes down to: "Thought for 4s, read 5 files", "Ran
// python3 -m unittest, 14 passed". Every word comes from the steps
// themselves; what is not known is left out. Also what the line says while
// the work goes on (`ActivityAction`, worked out in ChatView.swift).

import { executionStateLabel, isDiscountDrop, jsonArray, jsonObject, jsonString, type ExecutionState } from '../backend/types'
import { abbreviate, mcpParts, pathArgument, rowLabel, toolInfo } from './toolMetadata'
import {
  TranscriptFormat,
  agentGroupRunningCount,
  toolCallTarget,
  type AgentGroup,
  type ApprovalItem,
  type AssistantTurn,
  type ToolCallItem,
  type ToolGroup,
} from './transcript'
import type { ActivityStep } from './transcriptLayout'

/** `ActivitySummary.Part`. */
export interface ActivityPart {
  text: string
  /** Something went wrong here (drawn in `danger`). */
  isProblem: boolean
}

/** `ActivitySummary.text`: the parts as one sentence. */
export function activityText(parts: readonly ActivityPart[]): string {
  return parts.map((part) => part.text).join(', ')
}

/** `ActivitySummary(_:)`: the parts of the line, joined with ", " where they are drawn. */
export function activitySummary(steps: readonly ActivityStep[]): ActivityPart[] {
  const parts: ActivityPart[] = []
  const add = (text: string, isProblem = false) => parts.push({ text, isProblem })
  let hasThought = false
  let thought: number | null = null
  const calls: ToolCallItem[] = []
  let stopped = false
  const denied = new Set<string>()
  let notes = 0
  for (const step of steps) {
    switch (step.kind) {
      case 'assistant':
        hasThought = true
        if (step.thinkingDuration !== null) thought = (thought ?? 0) + step.thinkingDuration
        break
      case 'tools':
        calls.push(...step.calls)
        if (step.terminal === 'stopped') stopped = true
        break
      case 'approval':
        if (step.decision === 'deny') denied.add(step.id)
        break
      case 'notice':
        notes += step.detailLines.length
        break
    }
  }

  if (hasThought) add(thinkingLabel(thought).toLowerCase())

  // Calls of one kind count together, in the order the kinds came up.
  const byKind = new Map<string, { kind: Kind; calls: ToolCallItem[] }>()
  for (const call of calls) {
    const kind = kindOf(call)
    const key = `${kind.kind}:${kind.name ?? ''}`
    const known = byKind.get(key)
    if (known) known.calls.push(call)
    else byKind.set(key, { kind, calls: [call] })
  }
  // Refused and stopped calls are told apart from failed ones, and a
  // failure is told once.
  const refused = new Set(calls.filter((call) => call.approvalRequestId !== null && denied.has(call.approvalRequestId)).map((call) => call.id))
  const halted = new Set(stopped ? calls.filter((call) => call.status === 'failed' && call.summary === 'stopped').map((call) => call.id) : [])
  const failed = new Set(calls.filter((call) => call.status === 'failed' && !refused.has(call.id) && !halted.has(call.id)).map((call) => call.id))
  const alone = calls.length === 1
  for (const { kind, calls: group } of byKind.values()) {
    if (kind.kind !== 'ran' && group.every((call) => failed.has(call.id))) {
      add('could not ' + infinitive(phrase(kind, group, alone)), true)
      for (const call of group) failed.delete(call.id)
      continue
    }
    add(phrase(kind, group, alone))
    if (kind.kind !== 'ran') continue
    const results = group.map((call) => ({ call, result: commandResult(call) }))
    const tested = results.filter((entry) => entry.result.hasTests).at(-1)?.result
    const only = results.length === 1 ? results[0] : undefined
    if (tested) {
      if (tested.passed > 0 || tested.failed === 0) add(`${tested.passed} passed`)
      if (tested.failed > 0) {
        add(`${tested.failed} failed`, true)
        for (const entry of results) if (entry.result.failed > 0) failed.delete(entry.call.id)
      }
    } else if (only?.result.exit != null) {
      add(only.result.exit, failed.has(only.call.id))
      failed.delete(only.call.id)
    }
  }
  if (failed.size > 0) add(alone ? 'failed' : `${failed.size} call${failed.size === 1 ? '' : 's'} failed`, true)
  if (refused.size > 0) add(alone ? 'denied' : `${refused.size} denied`)
  if (halted.size > 0) add('stopped')

  if (parts.length === 0) {
    const approval = steps.find((step) => step.kind === 'approval')
    if (approval) add(approvalResolvedText(approval))
    else if (notes > 0) add(`${notes} run note${notes === 1 ? '' : 's'}`)
  }
  const first = parts[0]
  if (first) first.text = first.text.slice(0, 1).toUpperCase() + first.text.slice(1)
  return parts
}

/// `ActivitySummary.thinking(_:)`: "Thought for 4s"; the history keeps no
/// thinking times, and no one counts half a second. `seconds` is a `TimeInterval`.
export function thinkingLabel(seconds: number | null): string {
  if (seconds === null) return 'Thought'
  return seconds >= 1 ? `Thought for ${TranscriptFormat.duration(seconds)}` : 'Thought briefly'
}

const INFINITIVES: Record<string, string> = {
  edited: 'edit',
  created: 'create',
  searched: 'search',
  listed: 'list',
  ran: 'run',
  checked: 'check',
  looked: 'look',
  used: 'use',
  worked: 'work',
  started: 'start',
  asked: 'ask',
}

/** "edited app.py" → "edit app.py" */
function infinitive(text: string): string {
  const space = text.indexOf(' ')
  const word = space < 0 ? text : text.slice(0, space)
  const verb = INFINITIVES[word]
  return verb === undefined ? text : verb + text.slice(word.length)
}

/** `ActivitySummary.Kind`: what a call did, as far as the line tells calls apart. */
interface Kind {
  kind: 'read' | 'searched' | 'listed' | 'edited' | 'ran' | 'checked' | 'git' | 'remembered' | 'context' | 'web' | 'page' | 'browser' | 'agents' | 'asked' | 'server' | 'other'
  /** The MCP server, or the tool's label. */
  name?: string
}

function kindOf(call: ToolCallItem): Kind {
  switch (call.name) {
    case 'read_file':
      return { kind: 'read' }
    case 'search_code':
    case 'find_symbol':
    case 'find_references':
      return { kind: 'searched' }
    case 'list_files':
      return { kind: 'listed' }
    case 'apply_patch':
    case 'write_file':
      return { kind: 'edited' }
    case 'execute_command':
      return { kind: 'ran' }
    case 'run_validation':
      // Without a command it is the project's own checks.
      return { kind: argument(call, 'command') === null ? 'checked' : 'ran' }
    case 'git_status':
    case 'git_diff':
      return { kind: 'git' }
    case 'retrieve_memory':
      return { kind: 'remembered' }
    case 'inspect_context':
      return { kind: 'context' }
    case 'web_search':
      return { kind: 'web' }
    case 'web_fetch':
      return { kind: 'page' }
    case 'browser':
      return { kind: 'browser' }
    case 'spawn_agents':
    case 'send_input':
    case 'wait_agents':
    case 'read_agent':
    case 'close_agent':
      return { kind: 'agents' }
    case 'ask_user':
      return { kind: 'asked' }
    default: {
      const parts = mcpParts(call.name)
      return parts ? { kind: 'server', name: parts.server } : { kind: 'other', name: toolInfo(call.name).label.toLowerCase() }
    }
  }
}

/** `alone`: the only call of the line, which has room for the whole path. */
function phrase(kind: Kind, calls: ToolCallItem[], alone: boolean): string {
  const count = calls.length
  const only = count === 1 ? calls[0] : undefined
  const target = only ? toolCallTarget(only) : null
  switch (kind.kind) {
    case 'read':
      return 'read ' + filesPhrase(calls, alone)
    case 'edited':
      return (calls.every((call) => call.summary.startsWith('created')) ? 'created ' : 'edited ') + filesPhrase(calls, alone)
    case 'searched':
      if (target !== null) return `searched for “${abbreviate(target, 40)}”`
      return only ? 'searched the code' : `searched ${count} times`
    case 'listed':
      return 'listed files'
    case 'ran':
      if (target !== null) return `ran ${abbreviate(target, 60)}`
      return `ran ${count} command${count === 1 ? '' : 's'}`
    case 'checked':
      return 'ran the checks'
    case 'git':
      return 'checked Git'
    case 'remembered':
      return 'looked in memory'
    case 'context':
      return 'checked the context'
    case 'web':
      return only ? 'searched the web' : `searched the web ${count} times`
    case 'page': {
      const host = only ? hostOf(argument(only, 'url')) : null
      if (host !== null) return `read ${host}`
      return `read ${count} page${count === 1 ? '' : 's'}`
    }
    case 'browser':
      return 'used the browser'
    case 'agents': {
      const started = calls.reduce((sum, call) => sum + (call.name === 'spawn_agents' ? (jsonArray(jsonObject(call.arguments)?.agents)?.length ?? 0) : 0), 0)
      return started > 0 ? `started ${started} agent${started === 1 ? '' : 's'}` : 'worked with agents'
    }
    case 'asked':
      return 'asked you'
    case 'server':
    case 'other':
      return `used ${kind.name ?? ''}`
  }
}

/** "app.py", or "5 files" (a file read twice counts once). */
function filesPhrase(calls: ToolCallItem[], alone: boolean): string {
  const paths = [...new Set(calls.flatMap((call) => pathArgument(call) ?? []))]
  const path = paths[0]
  if (paths.length !== 1 || path === undefined) return `${Math.max(paths.length, 1)} file${paths.length > 1 ? 's' : ''}`
  return alone ? path : (path.split(/[\\/]/).filter((part) => part.length > 0).pop() ?? path)
}

function argument(call: ToolCallItem, key: string): string | null {
  return jsonString(jsonObject(call.arguments)?.[key])
}

function hostOf(url: string | null): string | null {
  if (url === null) return null
  try {
    return new URL(url).hostname || null
  } catch {
    return null
  }
}

// MARK: - Commands

/** `CommandResult`: how a command ended: the tests its output counts, and a non-zero exit. */
export interface CommandResult {
  passed: number
  failed: number
  hasTests: boolean
  /** "exit 1", "timed out"; null after a clean exit. */
  exit: string | null
}

/// Reading a long test log takes a while and never changes its answer. A
/// call object is replaced when it changes, so it is the key.
const results = new WeakMap<ToolCallItem, CommandResult>()

/** `CommandResult.of(_:)`. */
export function commandResult(call: ToolCallItem): CommandResult {
  const known = results.get(call)
  if (known) return known
  const result = parseCommandOutput(call.output?.content ?? '')
  // "cargo test → exit 101"
  const arrow = call.summary.lastIndexOf('→ ')
  if (arrow >= 0) {
    const status = call.summary.slice(arrow + 2)
    if (status.startsWith('TIMED OUT')) result.exit = 'timed out'
    else if (status.startsWith('exit ') && status !== 'exit 0') result.exit = status
  }
  results.set(call, result)
  return result
}

/** `CommandResult.parse(_:)`: the totals that cargo, pytest, unittest, Jest, Vitest and Swift print. */
export function parseCommandOutput(output: string): CommandResult {
  const result: CommandResult = { passed: 0, failed: 0, hasTests: false, exit: null }
  const total = (passed: number, failed: number) => {
    result.passed = passed
    result.failed = failed
    result.hasTests = true
  }
  for (const line of output.slice(-65_536).split(/[\r\n]+/)) {
    const verdict = line.includes(' passed') || line.includes(' failed')
    if (line.includes('test result: ')) {
      // One line per crate and per test binary.
      total(result.passed + (numberBefore(' passed', line) ?? 0), result.failed + (numberBefore(' failed', line) ?? 0))
    } else if (line.startsWith('Ran ') && numberBefore(' test', line) !== null) {
      total(numberBefore(' test', line) ?? 0, 0)
    } else if (line.startsWith('FAILED (') && result.hasTests) {
      result.failed = (numberAfter('failures=', line) ?? 0) + (numberAfter('errors=', line) ?? 0)
      result.passed = Math.max(0, result.passed - result.failed)
    } else if ((line.startsWith('=') && line.includes(' in ') && verdict) || (line.trim().startsWith('Tests') && verdict)) {
      total(numberBefore(' passed', line) ?? 0, numberBefore(' failed', line) ?? 0)
    } else if (line.includes('Executed ') && numberBefore(' tests, with ', line) !== null) {
      const failed = numberBefore(' failure', line) ?? 0
      total(Math.max(0, (numberBefore(' tests, with ', line) ?? 0) - failed), failed)
    }
  }
  return result
}

function numberBefore(word: string, line: string): number | null {
  const at = line.indexOf(word)
  const digits = at < 0 ? null : /\d+$/.exec(line.slice(0, at))
  return digits ? Number(digits[0]) : null
}

function numberAfter(word: string, line: string): number | null {
  const at = line.indexOf(word)
  const digits = at < 0 ? null : /^\d+/.exec(line.slice(at + word.length))
  return digits ? Number(digits[0]) : null
}

// MARK: - Approvals

/** `ApprovalCardView.resolvedText(_:)`: "Approved · cargo test". */
export function approvalResolvedText(item: ApprovalItem): string {
  const summary = item.request.summary.trim()
  const label = approvalDecisionLabel(item)
  return summary.length === 0 ? label : `${label} · ${summary}`
}

function approvalDecisionLabel(item: ApprovalItem): string {
  const isDiscount = isDiscountDrop(item.request)
  switch (item.decision) {
    case 'approve':
      return isDiscount ? 'Continued' : 'Approved'
    case 'approve_for_session':
      return isDiscount ? 'Always continue' : 'Approved for session'
    case 'deny':
      return isDiscount ? 'Cancelled' : 'Denied'
    case null:
      return 'Pending'
  }
}

// MARK: - Work in progress

/** `ActivityAction`: what the agent is doing right now, at the end of the transcript. */
export interface ActivityAction {
  text: string
  /** Long steps count their seconds from here. */
  since: Date | null
  /** False while it is the user's turn (an approval). */
  isWorking: boolean
}

/** `TranscriptRow.waiting(_:)`: the line above an open approval card says what it is held up by. */
export function waitingAction(steps: readonly ActivityStep[]): ActivityAction | null {
  const held = steps.some((step) => step.kind === 'tools' && step.calls.some((call) => call.status === 'running' && call.approvalRequestId !== null))
  return held ? { text: 'Waiting for approval', since: null, isWorking: false } : null
}

/** What `liveAction` reads of a running chat. */
export interface LiveRun {
  /** The run's state; null when no run is going. */
  state: ExecutionState | null
  /** The run waits for an approval or an answer. */
  isWaiting: boolean
  live: AssistantTurn | null
  liveTools: ToolGroup | null
  liveAgents: AgentGroup | null
  /** The committed steps of the activity still going on (`TranscriptLayout.tail`). */
  tail: readonly ActivityStep[]
}

/// `LiveTurnView.action(tools:)`: the running call, "Thinking", "Writing" or
/// the run's state. Null while it waits for the user, or for agents whose
/// own rows say so.
export function liveAction(run: LiveRun): ActivityAction | null {
  if (run.state === null || run.isWaiting) return null
  if (run.live && run.live.text.length > 0) return { text: 'Writing', since: null, isWorking: true }
  const agentsRun = run.liveAgents !== null && agentGroupRunningCount(run.liveAgents) > 0
  const call = runningCall(run, agentsRun)
  if (call) return { text: rowLabel(call).replaceAll('`', ''), since: call.startedAt, isWorking: true }
  if (run.live?.isThinking) return { text: 'Thinking', since: run.live.thinkingStarted, isWorking: true }
  if (agentsRun) return null
  return { text: executionStateLabel(run.state), since: null, isWorking: true }
}

/** The call in progress; one that only waits for agents is told by their card. */
function runningCall(run: LiveRun, agentsRun: boolean): ToolCallItem | null {
  const groups = [...run.tail.filter((step) => step.kind === 'tools'), ...(run.liveTools ? [run.liveTools] : [])]
  for (const group of groups.reverse()) {
    const call = group.calls.filter((entry) => entry.status === 'running' && !(agentsRun && (entry.name === 'spawn_agents' || entry.name === 'wait_agents'))).at(-1)
    if (call) return call
  }
  return null
}
