/**
 * Development only (loaded by webBridge.ts, so never in a Tauri build):
 * sample chats for looking at what a mock run does not produce (an approval,
 * questions, sub-agents, failures, a long message, each moment of a run).
 * Port of apps/macos/ContextAgent/Views/Chat/ChatPreviewData.swift, plus the
 * states UITestDriver.swift makes from it and the moments of a run.
 *
 * `await window.__ctxSamples('answer')` fills the selected chat (or a new one
 * of the selected project); `window.__ctxSamples()` lists the names. Nothing
 * reaches the backend: reload to get the real chat back.
 */
import type { ApprovalRequest, JSONObject, TaskStatus, ValidationRecord } from '../backend/types'
import {
  makeAgentGroup,
  makeAgentRun,
  makeApprovalItem,
  makeAssistantTurn,
  makeNoticeItem,
  makeOutcomeItem,
  makeToolCallItem,
  makeToolGroup,
  makeToolOutput,
  makeUserTurn,
  utf8Length,
  type AssistantTurn,
  type OutcomeItem,
  type ToolCallItem,
  type ToolCallStatus,
  type ToolGroup,
  type ToolGroupTerminal,
} from '../models/transcript'
import { useApp } from '../state/app'
import type { ChatState } from '../state/chat'
import { selectedChat, selectedProject } from '../state/selectors'

const TASK = 't1'

// MARK: - Pieces

function call(name: string, args: JSONObject, summary = '', options: { status?: ToolCallStatus; output?: string; ms?: number; startedAt?: Date } = {}): ToolCallItem {
  const status = options.status ?? 'succeeded'
  const { output } = options
  return makeToolCallItem({
    callId: crypto.randomUUID(),
    name,
    arguments: args,
    status,
    summary,
    durationMs: status === 'running' ? null : (options.ms ?? 12),
    output: output === undefined ? null : makeToolOutput(output, utf8Length(output), status === 'failed', name),
    startedAt: options.startedAt,
  })
}

function read(path: string): ToolCallItem {
  return call('read_file', { path }, `read ${path} lines 1-80 of 80`, { output: 'import json\nfrom http.server import BaseHTTPRequestHandler' })
}

function patch(path: string, added: number, removed: number, status: ToolCallStatus = 'succeeded'): ToolCallItem {
  const lines = (word: string, count: number) => Array.from({ length: count }, (_, index) => `${word} line ${index}`).join('\n')
  const summary = status === 'failed' ? `old_text was not found in ${path}` : `patched ${path} (1 edit(s))`
  return call('apply_patch', { path, edits: [{ old_text: lines('old', removed), new_text: lines('new', added) }] }, summary, { status })
}

function group(calls: ToolCallItem[], terminal: ToolGroupTerminal | null = 'done'): ToolGroup {
  return makeToolGroup({ calls, terminal })
}

function thought(seconds: number, text: string): AssistantTurn {
  return makeAssistantTurn({ reasoning: text, isStreaming: false, thinkingDuration: seconds })
}

function reply(text: string): AssistantTurn {
  return makeAssistantTurn({ text, isStreaming: false, taskId: TASK })
}

interface OutcomeOptions {
  summary?: string
  files?: string[]
  checks?: ValidationRecord[]
  open?: string[]
  repeats?: boolean
}

function outcome(status: TaskStatus, { summary = '', files = [], checks = [], open = [], repeats = true }: OutcomeOptions = {}): OutcomeItem {
  return makeOutcomeItem(
    {
      task_id: TASK,
      status,
      summary,
      modified_files: files,
      validation: checks,
      unresolved: open,
      steps: 6,
      model_calls: 5,
      tool_calls: 9,
      usage: { prompt_tokens: 18_200, completion_tokens: 1_400, source: 'reported' },
      cost_usd: 0.12,
      duration_ms: 42_000,
    },
    new Date(),
    repeats,
  )
}

function secondsAgo(seconds: number): Date {
  return new Date(Date.now() - seconds * 1000)
}

function run(chat: ChatState, step: number, seconds = 0): void {
  chat.status = { kind: 'running', progress: { state: 'INVESTIGATING', step, startedAt: secondsAgo(seconds) } }
}

// MARK: - The Mac app's samples

function finishedRun(chat: ChatState): void {
  const tests = '..............\n----------------------------------------------------------------------\nRan 14 tests in 0.021s\n\nOK'
  const { transcript } = chat
  transcript.append(
    makeUserTurn({
      text: 'Add rate limiting to the API, 60 requests a minute per client. Keep it in the standard library.\n\nAttached files:\n- services/api/app.py',
      messageId: 1,
      hasSnapshot: true,
    }),
  )
  transcript.append(thought(4.2, 'The server has no middleware.\n\nA limiter can sit at the top of do_GET.'))
  transcript.append(group(['services/api/app.py', 'services/api/test_app.py', 'services/api/store.py', 'README.md', 'Makefile'].map(read)))
  transcript.append(
    reply(
      'The API has no middleware, so I added a small sliding-window limiter and call it at the top of `do_GET`. Each client address gets 60 requests a minute. After that the server answers 429.',
    ),
  )
  transcript.append(group([patch('services/api/app.py', 38, 4), patch('services/api/test_app.py', 22, 0), patch('README.md', 4, 1)]))
  transcript.append(group([call('execute_command', { command: 'python3 -m unittest' }, 'python3 -m unittest → exit 0', { output: tests, ms: 2_100 })]))
  transcript.append(reply('All 14 tests pass, including two new ones for the limit. Limits live in memory, so they reset when the server restarts.'))
  transcript.append(outcome('completed', { files: ['services/api/app.py', 'services/api/test_app.py', 'README.md'] }))
}

function answer(chat: ChatState): void {
  finishedRun(chat)
  chat.transcript.append(makeUserTurn({ text: 'Return a Retry-After header too' }))
  run(chat, 1)
  chat.liveTools = group([call('apply_patch', { path: 'services/api/app.py' }, '', { status: 'running' })], null)
}

const FORMATTED = `The models are **listed as available** in the account, but **invocation is blocked** with "Operation not allowed". This means:

### The Problem

Your account can **see** the models in the catalogue (via \`list_models\`), but **cannot invoke** them. This is a **model access issue**.

There is a two-step process:

1. **Model visibility** — you have this (you can see 100 models)
2. **Model access** — you don't have this (can't actually use them)

### Why This Happens

The service requires you to **explicitly request access** to each model family in the console before you can invoke them. This is separate from permissions: even with full admin rights, you can't invoke a model until you've clicked "Enable".

## The **Fix**

You (or whoever owns the account) need to:

1. Go to **Console → Model access**
2. Click **"Manage model access"** or **"Enable specific models"**
3. Check the boxes for the models you want
   - some have a **use-case form**
4. Click **"Save changes"**

#### Afterwards

For **most models**, access is usually **granted instantly**. For **the others** there may be a form to fill out, but approval is typically automatic.`

function formatted(chat: ChatState): void {
  const { transcript } = chat
  transcript.append(makeUserTurn({ text: "Why can't I call the models?", messageId: 1 }))
  transcript.append(
    group([call('execute_command', { command: 'python3 check_models.py' }, 'python3 check_models.py → exit 1', { status: 'failed', output: 'Operation not allowed' })]),
  )
  transcript.append(reply(FORMATTED))
  transcript.append(outcome('completed'))
  transcript.append(makeUserTurn({ text: 'And then?' }))
  transcript.append(reply(FORMATTED))
  transcript.append(outcome('completed'))
  chat.status = { kind: 'finished', status: 'completed' }
}

const EXPLANATION = `## What happens

The server handles **one request at a time**, so a slow client holds up everyone else:

1. \`do_GET\` reads the whole catalogue
2. the socket stays open until the client is done
   - that is up to 30 seconds

| Clients | Before | After |
|---|---|---|
| 1 | 12 ms | 12 ms |
| 50 | 640 ms | 31 ms |

\`\`\`python
server = ThreadingHTTPServer(("", 8080), Handler)
server.serve_forever()
\`\`\`

> Limits live in memory.

See \`services/api/app.py\` for the rest.`

function troubles(chat: ChatState): void {
  const log = Array.from({ length: 40 }, (_, index) => `2026-10-21 10:00:${index + 1} GET /products/${index + 1} 200`).join('\n')
  const { transcript } = chat
  transcript.append(makeUserTurn({ text: `The server drops connections under load. This is the log:\n\n${log}`, messageId: 1 }))
  transcript.append(makeNoticeItem({ detailLines: ['checkpoint: before the run'] }))
  transcript.append(
    group([
      read('services/api/app.py'),
      patch('services/api/app.py', 3, 1, 'failed'),
      call('execute_command', { command: 'python3 -m unittest' }, 'python3 -m unittest → exit 1', { status: 'failed', output: 'Ran 14 tests in 0.021s\n\nFAILED (failures=2)' }),
    ]),
  )
  transcript.append(reply(EXPLANATION))
  transcript.append(
    outcome('blocked', {
      summary: 'Two tests still fail.',
      files: ['services/api/app.py'],
      checks: [
        { command: 'python3 -m unittest', passed: false, exit_code: 1, duration_ms: 2_100, summary: '2 of 14 failed' },
        { command: 'ruff check', passed: true, exit_code: 0, duration_ms: 300, summary: '' },
      ],
      open: ['test_limit_resets still fails', 'The README does not mention the new flag'],
      repeats: false,
    }),
  )
  transcript.append(makeUserTurn({ text: 'Try again' }))
  transcript.append(makeNoticeItem({ lines: ['The provider did not answer in time.'], isError: true }))
  chat.lastError = 'The provider did not answer in time.'
  chat.status = { kind: 'finished', status: 'failed' }
}

function approval(chat: ChatState): void {
  const done: ApprovalRequest = { id: 'approval_call_1', tool: 'execute_command', risk: 'execute', summary: 'run: python3 -m unittest', details: 'python3 -m unittest', reason: '' }
  const request: ApprovalRequest = {
    id: 'approval_call_2',
    tool: 'execute_command',
    risk: 'destructive',
    summary: 'run: git push --force-with-lease',
    details: 'git push --force-with-lease origin main',
    reason: 'Destructive commands always need approval.',
  }
  const { transcript } = chat
  transcript.append(makeUserTurn({ text: 'Run the tests, then push' }))
  transcript.append(
    group([call('execute_command', { command: 'python3 -m unittest' }, 'python3 -m unittest → exit 0', { output: 'Ran 14 tests in 0.021s\n\nOK' })]),
  )
  transcript.append(makeApprovalItem(done, new Date(), 'approve'))
  const push = call('execute_command', { command: 'git push --force-with-lease origin main' }, '', { status: 'running' })
  push.approvalRequestId = request.id
  transcript.append(reply('The tests pass, so I am pushing.'))
  transcript.append(group([push], null))
  transcript.append(makeApprovalItem(request))
  chat.pendingApproval = request
  run(chat, 3)
}

function ask(chat: ChatState): void {
  chat.pendingQuestion = {
    project_id: chat.projectId,
    session_id: chat.sessionId,
    request_id: 'question_0',
    questions: [
      {
        question: 'Where should the sessions live?',
        header: 'Storage',
        options: [
          { label: 'In memory (Recommended)', description: 'Fastest; lost on restart' },
          { label: 'SQLite', description: 'Survives restarts; one more table' },
        ],
        multi_select: false,
      },
    ],
  }
}

function agents(chat: ChatState): void {
  const explorer = makeAgentRun({
    id: 'agent-1',
    agentTaskId: 'a1',
    name: 'auth-explorer',
    mode: 'explore',
    objective: 'Find where sessions are created.',
    startedAt: secondsAgo(24),
    calls: [read('src/auth.rs'), call('search_code', { query: 'fn login' }, '', { status: 'running' })],
  })
  const fixer = makeAgentRun({
    id: 'agent-2',
    agentTaskId: 'a2',
    name: 'api-implementer',
    mode: 'implement',
    objective: 'Add the /sessions endpoint.',
    startedAt: secondsAgo(62),
    endedAt: new Date(),
    status: { kind: 'finished', status: 'completed' },
    calls: [patch('src/api.rs', 12, 0)],
  })
  chat.transcript.append(makeUserTurn({ text: 'Add a sessions endpoint. Use agents.' }))
  chat.transcript.append(group([call('spawn_agents', { agents: [{ name: 'auth-explorer' }, { name: 'api-implementer' }] }, 'started 2 agents')]))
  chat.liveAgents = makeAgentGroup({ agents: [explorer, fixer], startedAt: secondsAgo(62) })
  chat.followedAgentId = explorer.id
  ask(chat)
  run(chat, 3)
}

// MARK: - The moments of a run

function asked(chat: ChatState): void {
  chat.transcript.append(makeUserTurn({ text: 'Return a Retry-After header too', messageId: 1 }))
}

const FILLS = {
  /** A finished run with changed files, then a new one at work. */
  answer,
  /** `answer` with an activity line and the edited files opened. */
  expanded: answer,
  /** A long message, a failed run and a run that left things open. */
  troubles,
  /** `troubles` with its first message being edited. */
  edit: (chat) => {
    troubles(chat)
    chat.editingTurnId = chat.transcript.at(0)?.id ?? null
    chat.editingText = 'The server drops connections under load.'
  },
  /** Commands waiting for approval. */
  approval,
  /** Sub-agents at work and questions for the user. */
  agents,
  /** A long answer with headings, lists and much **bold**. */
  formatted,
  /** A question and a queued message above the composer. */
  stacked: (chat) => {
    formatted(chat)
    ask(chat)
    chat.queued = [{ text: 'Then update the README', images: [], files: [] }]
  },
  /** Sent, nothing back yet. */
  preparing: (chat) => {
    asked(chat)
    chat.status = { kind: 'running', progress: { state: 'PREPARING', step: 0, startedAt: new Date() } }
  },
  /** Reasoning streams in. */
  thinking: (chat) => {
    asked(chat)
    run(chat, 1, 6)
    chat.live = makeAssistantTurn({ reasoning: 'The limiter knows when the oldest request leaves the window, so the wait is that time minus now.', isThinking: true, thinkingStarted: secondsAgo(6), taskId: TASK })
  },
  /** A command that has run for a while. */
  command: (chat) => {
    asked(chat)
    chat.transcript.append(group([read('services/api/app.py'), patch('services/api/app.py', 3, 1)]))
    run(chat, 3, 48)
    chat.liveTools = group([call('execute_command', { command: 'python3 -m unittest' }, '', { status: 'running', startedAt: secondsAgo(34) })], null)
  },
  /** The answer streams in; a follow-up is queued. */
  writing: (chat) => {
    asked(chat)
    chat.transcript.append(group([patch('services/api/app.py', 3, 1)]))
    run(chat, 4, 21)
    chat.live = makeAssistantTurn({ text: 'The server now sends `Retry-After` with every 429. The value is the number of', taskId: TASK })
    chat.queued = [{ text: 'Then update the README', images: [], files: [] }]
  },
  /** The user pressed Stop, the run has not ended yet. */
  stopping: (chat) => {
    answer(chat)
    chat.cancelRequested = true
  },
  /** A run the user stopped. */
  stopped: (chat) => {
    asked(chat)
    chat.transcript.append(group([read('services/api/app.py'), call('execute_command', { command: 'python3 -m unittest' }, 'stopped', { status: 'failed' })], 'stopped'))
    chat.transcript.append(outcome('cancelled', { summary: 'Stopped by the user.', repeats: false }))
    chat.status = { kind: 'finished', status: 'cancelled' }
  },
  /** A finished run and what to ask next. */
  finished: (chat) => {
    finishedRun(chat)
    chat.suggestion = 'Return a Retry-After header too'
    chat.status = { kind: 'finished', status: 'completed' }
  },
  /** The history on its way. */
  loading: (chat) => {
    chat.status = { kind: 'loadingHistory' }
  },
  /** The history could not be read. */
  'history-error': (chat) => {
    chat.historyError = 'database is locked'
  },
} satisfies Record<string, (chat: ChatState) => void>

export type SampleName = keyof typeof FILLS

export const SAMPLE_NAMES = Object.keys(FILLS) as SampleName[]

function clear(chat: ChatState): void {
  chat.transcript.removeAll()
  chat.live = null
  chat.liveTools = null
  chat.liveAgents = null
  chat.followedAgentId = null
  chat.pendingApproval = null
  chat.pendingQuestion = null
  chat.lastError = null
  chat.lastErrorKind = null
  chat.historyError = null
  chat.editingTurnId = null
  chat.editingText = ''
  chat.suggestion = null
  chat.cancelRequested = false
  chat.queued = []
  chat.usage = null
  chat.costUsd = null
  chat.status = { kind: 'idle' }
}

/** The selected chat, or a new one of the selected project. */
async function chatToFill(): Promise<ChatState> {
  const existing = selectedChat(useApp.getState())
  if (existing) return existing
  const project = selectedProject(useApp.getState())
  if (!project) throw new Error('Open a project first.')
  const summary = await project.backend.sessionCreate(project.id, null)
  project.upsertSession(summary)
  await useApp.getState().selectSession(summary.id)
  return project.chat(summary.id)
}

function clickButton(label: string): void {
  const button = [...document.querySelectorAll('button')].find((candidate) => `${candidate.getAttribute('aria-label') ?? ''} ${candidate.textContent}`.includes(label))
  button?.click()
}

/** Shows `name` in the chat on screen; without a name, answers what there is. */
export async function showSample(name?: string): Promise<string | SampleName[]> {
  if (name === undefined || !SAMPLE_NAMES.includes(name as SampleName)) return SAMPLE_NAMES
  const chat = await chatToFill()
  const model = selectedProject(useApp.getState())?.info.model ?? null
  chat.update((c) => {
    clear(c)
    c.requestedModel = model
    c.runModels = { [TASK]: model }
    FILLS[name as SampleName](c)
  })
  useApp.getState().showChat()
  if (name === 'expanded') {
    await new Promise((resolve) => setTimeout(resolve, 300))
    clickButton('Thought for 4s')
    clickButton('Edited 3 files')
  }
  return name
}
