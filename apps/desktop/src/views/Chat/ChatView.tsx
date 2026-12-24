// Port of apps/macos/ContextAgent/Views/Chat/ChatView.swift: one chat: the
// committed transcript (a `TailWindow` with day separators), the live turn,
// auto-follow with a "Jump to latest" pill, the mod+F find bar, the
// model-mismatch notice, the Retry / Continue action row and the composer
// dock (the question card above the composer) floating over the bottom.

import { invoke } from '@tauri-apps/api/core'
import { memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { AppButton } from '../../components/AppButton'
import { IconButton } from '../../components/IconButton'
import { isModKey } from '../../components/platform'
import { Skeleton } from '../../components/Skeleton'
import { TailWindow, type TailWindowHandle } from '../../components/TailWindow'
import { Tooltip } from '../../components/Tooltip'
import { invalidateFileReferences, type FileReferenceContext } from '../../markdown/fileReferences'
import { liveAction, waitingAction } from '../../models/activitySummary'
import { useModelsDevVersion } from '../../models/modelsDev'
import { chatStatusProgress } from '../../models/reducer'
import { rowLabel } from '../../models/toolMetadata'
import { lastReplyId, toolGroupRunningCount, transcriptItemDate, type AssistantTurn, type TranscriptItem } from '../../models/transcript'
import {
  ActivityMemory,
  activityId,
  activityStep,
  isNotes,
  layoutEntryIndex,
  runContext,
  transcriptLayout,
  type ActivityStep,
  type RunContext,
  type TranscriptEntry,
} from '../../models/transcriptLayout'
import { relativePath, useApp, useChatValue, useProjectValue } from '../../state/app'
import type { ChatState } from '../../state/chat'
import type { ProjectState } from '../../state/project'
import { onFindInChat } from '../../state/keys'
import { projectById, useNeedsAPIKey } from '../../state/selectors'
import { Icon } from '../../theme/icons'
import { ComposerView } from '../Composer/ComposerView'
import { ActivityView } from './ActivityView'
import { AgentTimelineView } from './AgentTimelineView'
import { ApprovalCardView } from './ApprovalCardView'
import { useIsCompactChat } from './compactChat'
import { DaySeparator } from './DaySeparator'
import { FindBar } from './FindBar'
import { OutcomeCardView } from './OutcomeCardView'
import { QuestionCardView } from './QuestionCardView'
import { AssistantMessageView, FileReferencesContext, NoticeView, TranscriptHighlight, TranscriptTime } from './TranscriptItemViews'
import { UserMessageView } from './UserMessageView'
import styles from './ChatView.module.css'

// MARK: - Chat view

export interface ChatViewProps {
  chat: ChatState
}

/**
 * `ChatView` (ChatView.swift): one chat session: the find bar (when open),
 * the transcript pane with the composer floating over its end, and the
 * chat's `FileReferenceContext` for every markdown view inside. The `RewindSheet`
 * is mounted by the window (Shell).
 */
export function ChatView({ chat }: ChatViewProps) {
  const project = useApp((state) => projectById(state, chat.projectId))
  const compact = useIsCompactChat()
  const items = useTranscriptItems(chat)
  const files = useFileReferenceContext(project)

  const [findVisible, setFindVisible] = useState(false)
  const [findQuery, setFindQuery] = useState('')
  const [findCursor, setFindCursor] = useState(0)
  const trimmedQuery = findQuery.trim()
  const matches = useMemo(() => (findVisible ? findMatches(items, trimmedQuery) : []), [findVisible, items, trimmedQuery])
  const cursor = clampedCursor(findCursor, matches.length)
  const currentMatch = matches.length === 0 ? null : (matches[cursor] ?? null)

  const latest = useRef({ count: matches.length })
  useLayoutEffect(() => {
    latest.current = { count: matches.length }
  })

  const step = useCallback((delta: number) => {
    const count = latest.current.count
    if (count <= 0) return
    setFindCursor((current) => (((clampedCursor(current, count) + delta) % count) + count) % count)
  }, [])

  const showFind = useCallback(() => setFindVisible(true), [])

  const closeFind = useCallback(() => {
    setFindVisible(false)
    setFindCursor(0)
  }, [])

  const onQueryChange = useCallback((query: string) => {
    setFindQuery(query)
    // `.onChange(of: findQuery) { findCursor = 0 }`
    setFindCursor(0)
  }, [])

  // `.onReceive(findNotification)`: mod+F and the palette's "Find in Chat"
  // (state/keys.ts `findInChat`, which switches to the Chat tab first).
  useEffect(() => onFindInChat(showFind), [showFind])

  // mod+G / mod+shift+G cycle the matches while the bar is open (the view's
  // hidden shortcut buttons; mod+F itself is state/keys.ts').
  useEffect(() => {
    if (!findVisible) return
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.defaultPrevented || event.isComposing || event.altKey || !isModKey(event)) return
      if (event.key.toLowerCase() !== 'g') return
      event.preventDefault()
      step(event.shiftKey ? -1 : 1)
    }
    window.addEventListener('keydown', onKeyDown)
    return () => window.removeEventListener('keydown', onKeyDown)
  }, [findVisible, step])

  return (
    <FileReferencesContext.Provider value={files}>
      <div className={[styles.chat, compact ? styles.compact : ''].filter(Boolean).join(' ')}>
        {findVisible ? (
          <FindBar
            query={findQuery}
            onQueryChange={onQueryChange}
            matchCount={matches.length}
            cursor={cursor}
            onPrevious={() => step(-1)}
            onNext={() => step(1)}
            onClose={closeFind}
          />
        ) : null}
        <TranscriptPane key={chat.sessionId} chat={chat} items={items} root={project?.root ?? ''} findQuery={findVisible ? trimmedQuery : ''} currentMatch={currentMatch} />
      </div>
    </FileReferencesContext.Provider>
  )
}

/// File names in the transcript resolve against the chat's project (and its
/// changed files) and open through `AppState.reveal`. Memoised on the
/// project root, like the Swift context's `==`, so a rebuild of the chat
/// does not redraw every message. Swift's `isFile` asks the disk
/// synchronously; here it answers from the Inspector's file tree and from
/// `FolderListings`, which lists a folder the first time a name in it is
/// asked about and then redraws the messages once (the context changes
/// identity only when a listing brought new files).
function useFileReferenceContext(project: ProjectState | null): FileReferenceContext | null {
  const root = project?.root ?? null
  const [listingVersion, setListingVersion] = useState(0)
  const listings = useMemo(() => (project ? new FolderListings(project) : null), [project])
  const gitStatus = useProjectValue(project, (p) => p.gitStatus, null)

  useEffect(() => {
    if (!listings) return
    listings.attach(() => setListingVersion((version) => version + 1))
    return () => listings.detach()
  }, [listings])

  // The working tree changed (`ProjectState` already forgot the resolved
  // references): re-read the folders listed so far.
  const firstStatus = useRef(true)
  useEffect(() => {
    if (firstStatus.current) {
      firstStatus.current = false
      return
    }
    void listings?.refresh()
  }, [gitStatus, listings])

  return useMemo(() => {
    if (!project || !listings || root === null) return null
    return {
      root,
      changedPaths: () => project.gitStatus?.files.map((file) => file.path) ?? [],
      isFile: (absolute: string) => listings.isFile(absolute),
      perform: (reference, action) => useApp.getState().reveal(reference.path, project, action, reference.line ?? null),
    }
    // `listingVersion`: a listing brought new files, so names resolve differently.
  }, [project, listings, root, listingVersion])
}

/** Folders listed for file references per chat, at most (stray paths in prose must not list the disk at will). */
const MAX_LISTED_FOLDERS = 100

/// The file names of the project folders that file references in the
/// transcript point into: the Inspector's tree where it has listed the
/// folder, else a listing of its own (`fs_list_dir`), read once per folder.
class FolderListings {
  /** Repository-relative folder ("" for the root) → its file names; null while being listed. */
  private readonly folders = new Map<string, ReadonlySet<string> | null>()
  private timer: number | null = null
  /** Redraws the chat's messages; null while no chat view shows them. */
  private onChange: (() => void) | null = null

  constructor(private readonly project: ProjectState) {}

  /** Whether `absolute` names a file in the project; false (for now) while its folder is being listed. */
  isFile(absolute: string): boolean {
    const relative = relativePath(absolute, this.project.root)
    if (relative === absolute || relative.length === 0) return false
    const segments = relative.split('/')
    if (segments.some((segment) => segment.length === 0 || segment === '.' || segment === '..')) return false
    const name = segments.pop() ?? ''
    const parent = segments.join('/')
    const tree = this.project.fileTree.children.get(parent)
    if (tree) return tree.some((node) => node.path === relative && !node.isDirectory)
    const listed = this.folders.get(parent)
    if (listed !== undefined) return listed?.has(name) ?? false
    if (this.folders.size < MAX_LISTED_FOLDERS) void this.list(parent)
    return false
  }

  /// Re-reads the folders listed so far (the working tree changed); redraws
  /// only when one of them changed.
  async refresh(): Promise<void> {
    let changed = false
    for (const [parent, names] of [...this.folders.entries()]) {
      if (names === null) continue
      const fresh = await this.read(parent)
      if (fresh.size !== names.size || [...fresh].some((name) => !names.has(name))) {
        this.folders.set(parent, fresh)
        changed = true
      }
    }
    if (changed) this.schedule()
  }

  attach(onChange: () => void): void {
    this.onChange = onChange
  }

  /** The chat view went away (or StrictMode re-runs its effects): listings may still arrive, nothing redraws. */
  detach(): void {
    this.onChange = null
    if (this.timer !== null) window.clearTimeout(this.timer)
    this.timer = null
  }

  private async list(parent: string): Promise<void> {
    this.folders.set(parent, null)
    const names = await this.read(parent)
    this.folders.set(parent, names)
    if (names.size > 0) this.schedule()
  }

  private async read(parent: string): Promise<ReadonlySet<string>> {
    try {
      const entries = await invoke<Array<{ name: string; is_dir: boolean }>>('fs_list_dir', { path: this.project.fileTree.absolutePath(parent) })
      return new Set(entries.filter((entry) => !entry.is_dir).map((entry) => entry.name))
    } catch {
      return new Set()
    }
  }

  /** One redraw for the listings that arrive together. */
  private schedule(): void {
    if (this.timer !== null || this.onChange === null) return
    this.timer = window.setTimeout(() => {
      this.timer = null
      invalidateFileReferences()
      this.onChange?.()
    }, 50)
  }
}

// MARK: - Transcript snapshot

/// The committed items as an array that changes identity only when the
/// transcript does (an item appended, replaced or removed), not on every
/// streamed delta: the rows and the find matches memoise on it, so a
/// running task redraws only the live turn (Swift rule 8).
interface TranscriptSnapshot {
  version: number
  items: readonly TranscriptItem[]
  revision: number
}

const snapshots = new WeakMap<ChatState, TranscriptSnapshot>()

function transcriptRevision(chat: ChatState): number {
  const current = chat.transcript.items
  const snapshot = snapshots.get(chat)
  if (!snapshot) {
    snapshots.set(chat, { version: chat.version, items: [...current], revision: 0 })
    return 0
  }
  if (snapshot.version === chat.version) return snapshot.revision
  snapshot.version = chat.version
  let same = snapshot.items.length === current.length
  for (let index = current.length - 1; same && index >= 0; index -= 1) {
    if (snapshot.items[index] !== current[index]) same = false
  }
  if (!same) {
    snapshot.items = [...current]
    snapshot.revision += 1
  }
  return snapshot.revision
}

function useTranscriptItems(chat: ChatState): readonly TranscriptItem[] {
  useApp(() => transcriptRevision(chat))
  return snapshots.get(chat)?.items ?? chat.transcript.items
}

// MARK: - Transcript pane

interface FindMatch {
  itemId: string
  occurrence: number
}

interface TranscriptPaneProps {
  chat: ChatState
  items: readonly TranscriptItem[]
  /** The project's folder: tool calls may name files by full path. */
  root: string
  /** Find-in-chat query (empty when the find bar is closed). */
  findQuery: string
  currentMatch: FindMatch | null
}

/** Unloaded messages, while the user scrolls to them: exchanges of varied shapes, 140 px plus 20 px. */
const SKELETON_EXCHANGE_HEIGHT = 160
const SKELETON_SHAPES: ReadonlyArray<{ question: number; reply: number[] }> = [
  { question: 0.42, reply: [1, 0.94, 0.62] },
  { question: 0.3, reply: [0.97, 1, 0.88, 0.4] },
  { question: 0.55, reply: [0.9, 0.7] },
  { question: 0.36, reply: [1, 0.96, 0.8, 0.92, 0.5] },
]

function skeletonExchange(index: number): ReactNode {
  const shape = SKELETON_SHAPES[index % SKELETON_SHAPES.length] ?? SKELETON_SHAPES[0]
  if (!shape) return null
  return (
    <div className={styles.skeletonExchange}>
      <Skeleton.Exchange question={shape.question} reply={shape.reply} />
    </div>
  )
}

function entryKey(entry: TranscriptEntry): string {
  return entry.id
}

/** `ChatMetrics.spacing`; the same as `--chat-row-gap`. */
const ROW_GAP = 14
/** The dock before it is measured: the composer with nothing typed. */
const INITIAL_DOCK_HEIGHT = 152

/**
 * `TranscriptPane` (ChatView.swift): the scrolling transcript: header
 * (history skeleton, history error, model notice), the committed rows in a
 * `TailWindow` (pages of 20, at most 60, the rest as space at the average
 * row height with skeleton exchanges next to the loaded rows), the live
 * turn and the action row. The composer dock floats over its bottom, and
 * the "Jump to latest" pill above that.
 */
function TranscriptPane({ chat, items, root, findQuery, currentMatch }: TranscriptPaneProps) {
  const handleRef = useRef<TailWindowHandle>(null)
  const [atBottom, setAtBottom] = useState(true)
  const [dockHeight, setDockHeight] = useState(INITIAL_DOCK_HEIGHT)
  const [memory] = useState(() => new ActivityMemory())

  const running = useChatValue(chat, (c) => c.status.kind === 'running', false)
  const showActionRow = useChatValue(chat, actionRowVisible, false)

  const layout = useMemo(() => transcriptLayout(items, running), [items, running])
  const tail = useMemo(() => stepsOf(items, layout.tail), [items, layout])
  // Read back only for the rows on screen, and once per committed change.
  const runs = useMemo(() => {
    const known = new Map<number, RunContext>()
    return (index: number): RunContext => {
      const run = known.get(index) ?? runContext(items, index, root, memory)
      known.set(index, run)
      return run
    }
  }, [items, root, memory])

  const matchIndex = useMemo(() => (currentMatch === null ? -1 : items.findIndex((item) => item.id === currentMatch.itemId)), [items, currentMatch])
  const matchRow = matchIndex < 0 ? null : layoutEntryIndex(layout, matchIndex)
  const reportableId = useMemo(() => (running ? null : lastReplyId(items)), [running, items])

  const renderEntry = (entry: TranscriptEntry, row: number) => {
    const first = entry.indices[0] ?? 0
    const run = items[first]?.kind === 'outcome' ? runs(first) : null
    const next = layout.entries[row + 1]?.indices[0]
    return (
      <TranscriptRow
        entry={entry}
        items={entry.indices.flatMap((index) => items[index] ?? [])}
        separator={separatorAt(items, layout.entries, row)}
        chat={chat}
        run={run}
        findQuery={findQuery}
        isCurrentMatch={row === matchRow}
        isReportable={entry.id === reportableId}
        hasFooter={next !== undefined && items[next]?.kind === 'outcome'}
        isLatest={run?.isLast === true && !running}
        memory={memory}
      />
    )
  }

  // A new run follows the bottom again (`onChange(of: chat.status.isRunning)`).
  const wasRunning = useRef(running)
  useEffect(() => {
    if (running && !wasRunning.current) handleRef.current?.jumpToLatest({ animated: true })
    wasRunning.current = running
  }, [running])

  // A find match: stop following and bring its row into view, loading a page
  // around it when it lies outside the loaded window.
  const matchRowRef = useRef(matchRow)
  useLayoutEffect(() => {
    matchRowRef.current = matchRow
  })
  const matchKey = currentMatch ? `${currentMatch.itemId}\u0000${currentMatch.occurrence}` : null
  useEffect(() => {
    const handle = handleRef.current
    if (matchKey === null || !handle) return
    if (matchRowRef.current === null) {
      // Part of the work still going on, below the rows.
      handle.stopFollowing()
      const scroller = handle.element
      scroller?.scrollTo({ top: scroller.scrollHeight })
      return
    }
    handle.loadAround(matchRowRef.current, { block: 'center', animated: true })
    // `matchKey` carries the occurrence: stepping within one item scrolls again.
  }, [matchKey])

  const followIfNeeded = useCallback(() => handleRef.current?.followIfNeeded(), [])
  const jumpToLatest = useCallback(() => handleRef.current?.jumpToLatest({ animated: true }), [])

  return (
    <div className={styles.pane}>
      <TailWindow
        ref={handleRef}
        items={layout.entries}
        itemKey={entryKey}
        renderItem={renderEntry}
        page={20}
        limit={60}
        rowGap={ROW_GAP}
        bottomInset={dockHeight + 22}
        renderPlaceholder={skeletonExchange}
        placeholderRowHeight={SKELETON_EXCHANGE_HEIGHT}
        contentClassName={styles.content}
        onAtBottomChange={setAtBottom}
        header={<TranscriptHeader chat={chat} />}
        footer={
          <>
            {running ? <LiveTurnView chat={chat} tail={tail} memory={memory} onGrow={followIfNeeded} /> : null}
            {showActionRow ? <ActionRow chat={chat} /> : null}
          </>
        }
      />
      <JumpToLatestPill visible={!atBottom} bottom={dockHeight + 12} onClick={jumpToLatest} />
      <ComposerDock chat={chat} onHeightChange={setDockHeight} />
    </div>
  )
}

function stepsOf(items: readonly TranscriptItem[], indices: readonly number[]): ActivityStep[] {
  return indices.flatMap((index) => {
    const item = items[index]
    return (item && activityStep(item)) ?? []
  })
}

/** Retry / Continue / Open Settings after a failed, cancelled or blocked run. */
function actionRowVisible(chat: ChatState): boolean {
  const status = chat.status
  if (status.kind === 'running' || status.kind === 'loadingHistory') return false
  if (chat.lastError !== null) return true
  return status.kind === 'finished' && status.status !== 'completed'
}

/// A centred day label before the first row (unless today) and whenever the
/// calendar day changes (the row before a window's first one counts).
function separatorAt(items: readonly TranscriptItem[], entries: readonly TranscriptEntry[], row: number): string | null {
  const dateOf = (entry: TranscriptEntry | undefined) => {
    const item = items[entry?.indices[0] ?? -1]
    return item ? transcriptItemDate(item) : null
  }
  const date = dateOf(entries[row])
  if (date === null) return null
  const previous = dateOf(entries[row - 1])
  const isSameDay = previous ? TranscriptTime.sameDay(previous, date) : TranscriptTime.isToday(date)
  return isSameDay ? null : TranscriptTime.dayLabel(date)
}

interface TranscriptRowProps {
  entry: TranscriptEntry
  /** What the row stands for: the steps of one activity line, or one item. */
  items: readonly TranscriptItem[]
  separator: string | null
  chat: ChatState
  /** The run an outcome ends. */
  run: RunContext | null
  /** Find-in-chat query (empty when the find bar is closed). */
  findQuery: string
  /** The find cursor points into this row. */
  isCurrentMatch: boolean
  /** The chat's last reply, the only one that offers Report. */
  isReportable: boolean
  /** The run's footer is the next row. */
  hasFooter: boolean
  /** The outcome of the chat's last run, and nothing is running. */
  isLatest: boolean
  memory: ActivityMemory
}

/// One committed row under its day separator; the current find match gets an
/// accent ring. The pane draws anew with every committed change: a row
/// compares what it shows, and keeps its output while that is the same.
const TranscriptRow = memo(function TranscriptRow({ entry, items, separator, chat, run, findQuery, isCurrentMatch, isReportable, hasFooter, isLatest, memory }: TranscriptRowProps) {
  const highlight = findQuery.length === 0 ? null : findQuery
  const item = items[0]
  let content: ReactNode = null
  if (entry.isActivity) {
    const steps = items.flatMap((step) => activityStep(step) ?? [])
    content = <ActivityView id={entry.id} steps={steps} action={waitingAction(steps)} isCurrentMatch={isCurrentMatch} memory={memory} chat={chat} />
  } else {
    switch (item?.kind) {
      case 'user':
        content = <UserMessageView turn={item} highlight={highlight} chat={chat} />
        break
      case 'assistant':
        content = <AssistantMessageView turn={item} projectId={isReportable ? chat.projectId : null} hasFooter={hasFooter} />
        break
      case 'agents':
        content = <AgentTimelineView group={item} chat={chat} />
        break
      case 'approval':
        content = <ApprovalCardView item={item} chat={chat} />
        break
      case 'outcome':
        content = <OutcomeCardView item={item} chat={chat} run={run} isLatest={isLatest} />
        break
      case 'notice':
        content = <NoticeView item={item} highlight={highlight} />
        break
    }
  }
  return (
    <div className={styles.entry}>
      {separator !== null ? <DaySeparator label={separator} /> : null}
      <div className={styles.row}>
        {content}
        {isCurrentMatch ? <div className={styles.matchRing} aria-hidden="true" /> : null}
      </div>
    </div>
  )
}, isSameRow)

function isSameRow(previous: TranscriptRowProps, next: TranscriptRowProps): boolean {
  return (
    previous.entry.id === next.entry.id &&
    previous.entry.isActivity === next.entry.isActivity &&
    previous.items.length === next.items.length &&
    previous.items.every((item, index) => item === next.items[index]) &&
    previous.separator === next.separator &&
    previous.chat === next.chat &&
    previous.run?.prompt === next.run?.prompt &&
    previous.run?.reply === next.run?.reply &&
    previous.run?.changes === next.run?.changes &&
    previous.findQuery === next.findQuery &&
    previous.isCurrentMatch === next.isCurrentMatch &&
    previous.isReportable === next.isReportable &&
    previous.hasFooter === next.hasFooter &&
    previous.isLatest === next.isLatest &&
    previous.memory === next.memory
  )
}

// MARK: - Header

/** The pane's header: the history skeleton, the history error and the model notice. */
function TranscriptHeader({ chat }: { chat: ChatState }) {
  const loading = useChatValue(chat, (c) => c.status.kind === 'loadingHistory', false)
  const historyError = useChatValue(chat, (c) => c.historyError, null)
  const sessionModel = useChatValue(chat, (c) => c.summary.model.trim(), '')
  const projectModel = useApp((state) => projectById(state, chat.projectId)?.info.model ?? '')
  const [dismissed, setDismissed] = useState(false)
  // "This chat was started with X; new messages use Y" when they differ (once per selection).
  const mismatch = sessionModel.length > 0 && projectModel.length > 0 && projectModel !== sessionModel
  return (
    <>
      {loading ? (
        <div className={styles.historySkeleton}>
          <Skeleton.Transcript />
        </div>
      ) : null}
      {historyError !== null ? (
        <div className={styles.historyError}>
          <Icon name="warning" size={12} className={styles.historyErrorIcon} />
          <span className={`${styles.historyErrorText} selectable`}>Could not load history: {historyError}</span>
          <span className={styles.flexSpacer} />
          <AppButton height={28} onClick={() => void useApp.getState().selectSession(chat.sessionId)}>
            Retry
          </AppButton>
        </div>
      ) : null}
      {mismatch && !dismissed ? <ModelMismatchNotice sessionModel={sessionModel} projectModel={projectModel} onDismissed={() => setDismissed(true)} /> : null}
    </>
  )
}

/// `ModelMismatchNotice`: "This chat was started with <session model>; new
/// messages use <project model>", dismissible (it fades out).
function ModelMismatchNotice({ sessionModel, projectModel, onDismissed }: { sessionModel: string; projectModel: string; onDismissed: () => void }) {
  useModelsDevVersion()
  // `modelDisplayName` names models after the configured endpoint's catalogue.
  useApp((state) => state.config?.model.base_url ?? '')
  const [leaving, setLeaving] = useState(false)
  const app = useApp.getState()
  const dismiss = () => {
    if (leaving) return
    if (window.matchMedia?.('(prefers-reduced-motion: reduce)').matches) {
      onDismissed()
      return
    }
    setLeaving(true)
    window.setTimeout(onDismissed, 150)
  }
  return (
    <div className={[styles.mismatch, leaving ? styles.leaving : ''].filter(Boolean).join(' ')} role="group">
      <Icon name="info" size={11} className={styles.mismatchIcon} />
      <span className={styles.mismatchText}>
        This chat was started with {app.modelDisplayName(sessionModel)}; new messages use {app.modelDisplayName(projectModel)}
      </span>
      <span className={styles.flexSpacer} />
      <IconButton icon="close" label="Dismiss" size={11} onClick={dismiss} />
    </div>
  )
}

// MARK: - Live turn

interface LiveTurnViewProps {
  chat: ChatState
  /** The committed steps of the activity still going on (`TranscriptLayout.tail`). */
  tail: readonly ActivityStep[]
  memory: ActivityMemory
  /** Fires whenever the live content grows, so the pane can keep following. */
  onGrow: () => void
}

/**
 * `LiveTurnView` (ChatView.swift): the streaming part of the current run:
 * the activity line with what the agent does now, the message being
 * written, and the live sub-agents.
 */
function LiveTurnView({ chat, tail, memory, onGrow }: LiveTurnViewProps) {
  const live = useChatValue(chat, (c) => c.live, null)
  const liveTools = useChatValue(chat, (c) => c.liveTools, null)
  const liveAgents = useChatValue(chat, (c) => c.liveAgents, null)
  const state = useChatValue(chat, (c) => chatStatusProgress(c.status)?.state ?? null, null)
  const isWaiting = useChatValue(chat, (c) => c.pendingApproval !== null || c.pendingQuestion !== null, false)

  const growth = [
    live?.text.length ?? 0,
    live?.reasoning.length ?? 0,
    liveTools?.calls.length ?? 0,
    liveTools ? toolGroupRunningCount(liveTools) : 0,
    live?.isThinking ? 1 : 0,
    liveAgents?.agents.reduce((sum, agent) => sum + agent.calls.length, 0) ?? 0,
  ].join(':')
  useEffect(() => onGrow(), [growth, onGrow])

  const tools = liveTools && liveTools.calls.length > 0 ? liveTools : null
  const thinking = useLiveThinking(live)
  const writing = live && live.text.length > 0 ? live : null
  const agents = liveAgents && liveAgents.agents.length > 0 ? liveAgents : null
  const work = tail.find((step) => !isNotes(step)) ?? tools ?? thinking
  const action = liveAction({ state, isWaiting, live, liveTools: tools, liveAgents: agents, tail })
  // Below a message a line of its own says what goes on.
  const actionBelow = writing !== null
  const showsActivity = work !== null || (action !== null && !actionBelow)
  if (!showsActivity && !writing && !agents) return null
  const id = activityId(work?.id ?? 'next')
  return (
    <div className={styles.live}>
      {showsActivity ? <ActivityView key={id} id={id} steps={tail} liveTools={tools} liveThinking={thinking} action={actionBelow ? null : action} memory={memory} chat={chat} /> : null}
      {writing ? <AssistantMessageView turn={writing} /> : null}
      {agents ? <AgentTimelineView group={agents} chat={chat} /> : null}
      {actionBelow && action ? <ActivityView id="activity-writing" steps={NO_STEPS} action={action} chat={chat} /> : null}
    </div>
  )
}

const NO_STEPS: readonly ActivityStep[] = []

/// The reasoning of the live turn alone, the same object until the reasoning
/// changes: the text streaming after it is no change of the activity line.
function useLiveThinking(live: AssistantTurn | null): AssistantTurn | null {
  const [thinking, setThinking] = useState<AssistantTurn | null>(null)
  const next = live && live.reasoning.length > 0 ? live : null
  const isSame =
    next === null || thinking === null
      ? next === thinking
      : next.id === thinking.id && next.reasoning === thinking.reasoning && next.isThinking === thinking.isThinking && next.thinkingDuration === thinking.thinkingDuration
  if (!isSame) setThinking(next && { ...next, text: '' })
  return thinking
}

// MARK: - Action row

/// `ActionRow`: Retry · Continue (blocked) · Open Settings → Model (when the
/// endpoint is the likely cause: no key at all, an auth failure, or a probe
/// that could not reach or use the endpoint).
function ActionRow({ chat }: { chat: ChatState }) {
  const hasLastUserText = useChatValue(chat, (c) => c.transcript.lastUserText !== null, false)
  const blocked = useChatValue(chat, (c) => c.status.kind === 'finished' && c.status.status === 'blocked', false)
  const errorKind = useChatValue(chat, (c) => c.lastErrorKind, null)
  const needsKey = useNeedsAPIKey()
  const showsModelSettings = needsKey || errorKind === 'provider_auth' || errorKind === 'provider_unsupported' || errorKind === 'provider_connection'
  return (
    <div className={styles.actionRow}>
      <Tooltip content="Send the last message again">
        <AppButton height={28} icon="refresh" disabled={!hasLastUserText} onClick={() => void useApp.getState().retry(chat)}>
          Retry
        </AppButton>
      </Tooltip>
      {blocked ? (
        <Tooltip content="Ask the agent to continue with the unresolved items">
          <AppButton height={28} onClick={() => void useApp.getState().send('Continue with the unresolved items')}>
            Continue
          </AppButton>
        </Tooltip>
      ) : null}
      {showsModelSettings ? (
        <AppButton height={28} onClick={() => useApp.getState().openSettings('model')}>
          Open Settings → Model
        </AppButton>
      ) : null}
    </div>
  )
}

// MARK: - Jump to latest

/** `JumpToLatestPill`: over the end of the transcript, above the composer, while the view is away from it. */
function JumpToLatestPill({ visible, bottom, onClick }: { visible: boolean; bottom: number; onClick: () => void }) {
  return (
    <button
      type="button"
      className={[styles.pill, visible ? styles.pillShown : ''].filter(Boolean).join(' ')}
      style={{ bottom }}
      onClick={onClick}
      aria-hidden={!visible}
      tabIndex={visible ? 0 : -1}
    >
      <Icon name="arrowDown" size={11} />
      <span>Jump to latest</span>
    </button>
  )
}

// MARK: - Composer dock

/// `ComposerDock`: the composer floating over the end of the transcript,
/// with the agent's question card above it while one waits. It lies beside
/// the transcript's scroller, not in it: the wheel over the composer does not
/// move the transcript.
const ComposerDock = memo(function ComposerDock({ chat, onHeightChange }: { chat: ChatState; onHeightChange: (height: number) => void }) {
  const ref = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    const element = ref.current
    if (!element) return
    const report = () => onHeightChange(Math.ceil(element.getBoundingClientRect().height))
    report()
    const observer = new ResizeObserver(report)
    observer.observe(element)
    return () => observer.disconnect()
  }, [onHeightChange])
  return (
    <div ref={ref} className={styles.dock}>
      <div className={styles.dockColumn}>
        <QuestionCardView chat={chat} />
        <ComposerView chat={chat} />
      </div>
    </div>
  )
})

// MARK: - Find

function clampedCursor(cursor: number, count: number): number {
  if (count <= 0) return 0
  return ((cursor % count) + count) % count
}

/** `FindMatch.all(in:query:)`: one match per occurrence of `query` in each item's searchable text. */
function findMatches(items: readonly TranscriptItem[], query: string): FindMatch[] {
  if (query.length === 0) return []
  const out: FindMatch[] = []
  for (const item of items) {
    const count = TranscriptHighlight.occurrences(query, searchableText(item))
    for (let occurrence = 0; occurrence < count; occurrence += 1) out.push({ itemId: item.id, occurrence })
  }
  return out
}

/** `FindMatch.searchableText(_:)`. */
function searchableText(item: TranscriptItem): string {
  switch (item.kind) {
    case 'user':
    case 'assistant':
      return item.text
    case 'tools':
      return item.calls.map((call) => rowLabel(call) + ' ' + call.summary).join('\n')
    case 'agents':
      return item.agents
        .map((agent) =>
          [agent.name, agent.objective, agent.report?.summary ?? '', ...agent.calls.map((call) => rowLabel(call) + ' ' + call.summary)].join('\n'),
        )
        .join('\n')
    case 'approval':
      return item.request.summary + '\n' + item.request.details
    case 'outcome':
      return item.outcome.summary + '\n' + item.outcome.modified_files.join('\n')
    case 'notice':
      return [...item.lines, ...item.detailLines].join('\n')
  }
}
