import { memo, useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode, type RefObject } from 'react'
import { sessionUpdatedDate } from '../../backend/types'
import { BareButton } from '../../components/AppButton'
import { useReducedMotion } from '../../components/BrailleSpinner'
import { IconButton } from '../../components/IconButton'
import { MenuButton, type MenuItems } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { formatShortcut, modLabel } from '../../components/platform'
import { ResizeHandle } from '../../components/ResizeHandle'
import { Skeleton } from '../../components/Skeleton'
import { Tooltip } from '../../components/Tooltip'
import { languageDisplayName } from '../../markdown/highlighter'
import { setPref, usePref } from '../../models/preferences'
import { TranscriptFormat } from '../../models/transcript'
import { useApp, useProjectValue, type EditorPanel } from '../../state/app'
import { ChatState } from '../../state/chat'
import { editors, focusCode, openInEditor, save, useDocumentValue, useEditorDocument, useEditorWorkspace, type EditorDocument, type EditorWorkspace } from '../../state/editor'
import type { ProjectState } from '../../state/project'
import { projectById, selectedChat } from '../../state/selectors'
import { Icon, type IconName } from '../../theme/icons'
import { ChangesSidePane } from '../Changes/ChangesView'
import { ChatView } from '../Chat/ChatView'
import { CompactChatContext } from '../Chat/compactChat'
import { EmptyChatView } from '../Chat/EmptyChatView'
import { FilesTab } from '../Inspector/FilesTab'
import { EditorTerminalPanel } from '../Inspector/TerminalTab'
import { EditorView } from './EditorView'
import { SearchPane } from './SearchPane'
import styles from './EditorModeView.module.css'

// Port of apps/macos/ContextAgent/Views/Editor/EditorModeView.swift.

/**
 * Everything under the top bar while the window is in Editor mode: icon
 * rail · files, search or changes · the open files over the terminal · the
 * chat, with a status bar along the bottom.
 */
export function EditorModeView() {
  // The project object only (its version bumps on every chat event).
  const project = useApp((state) => projectById(state, state.selectedProjectId))
  return project ? <EditorMode key={project.id} project={project} /> : null
}

function EditorMode({ project }: { project: ProjectState }) {
  const workspace = editors(project)
  useEffect(() => {
    if (workspace.selected) focusCode()
  }, [workspace])
  return (
    <div className={styles.root}>
      <EditorPanes project={project} />
      <EditorStatusBar project={project} workspace={workspace} />
    </div>
  )
}

// MARK: - Panes

/** Defaults, and how far each pane narrows before its neighbours give way. */
const RAIL_WIDTH = 44
const PANEL = { size: 228, min: 180, max: 480 }
const CHAT = { size: 368, min: 320, max: 720 }
const TERMINAL = { size: 176, min: 100 }
const CENTRE_MIN = 360
const CODE_MIN = 160
const PANE_ANIMATION_MS = 200

/** The remembered widths, narrowed to the window: the chat gives way first, then the left pane. They grow back with the window. */
function paneWidths(room: number, panelWidth: number | null, chatWidth: number | null): { panel: number; chat: number } {
  let panel = panelWidth === null ? 0 : Math.max(panelWidth, PANEL.min)
  let chat = chatWidth === null ? 0 : Math.max(chatWidth, CHAT.min)
  let excess = panel + chat - room
  if (excess > 0 && chat > 0) {
    const cut = Math.min(excess, chat - CHAT.min)
    chat -= cut
    excess -= cut
  }
  if (excess > 0 && panel > 0) panel -= Math.min(excess, panel - PANEL.min)
  return { panel, chat }
}

/// The panes side by side. It reads their sizes and which are open, nothing
/// of the file being edited, so typing redraws none of them.
const EditorPanes = memo(function EditorPanes({ project }: { project: ProjectState }) {
  const panesRef = useRef<HTMLDivElement>(null)
  const available = useElementSize(panesRef)
  const openPanel = useApp((state) => state.editorPanel)
  const chatVisible = useApp((state) => state.editorChatVisible)
  const terminalVisible = useApp((state) => state.editorTerminalVisible)
  const panelPref = usePref('editorPanelWidth')
  const chatPref = usePref('editorChatWidth')
  const terminalPref = usePref('editorTerminalHeight')
  // A closing pane keeps its content and width until it is out.
  const lastPanel = useRef<EditorPanel>(openPanel ?? 'files')
  if (openPanel !== null) lastPanel.current = openPanel

  const room = available.width - RAIL_WIDTH - CENTRE_MIN
  const widths = paneWidths(room, openPanel === null ? null : panelPref, chatVisible ? chatPref : null)
  const panelMax = Math.max(PANEL.min, Math.min(PANEL.max, room - (chatVisible ? CHAT.min : 0)))
  const chatMax = Math.max(CHAT.min, Math.min(CHAT.max, room - widths.panel))
  const terminalMax = Math.max(TERMINAL.min, available.height - CODE_MIN)
  const terminalHeight = Math.min(Math.max(terminalPref, TERMINAL.min), terminalMax)

  return (
    <div ref={panesRef} className={styles.panes}>
      <ActivityRail project={project} />
      <SlidingPane
        edge="leading"
        visible={openPanel !== null}
        size={widths.panel}
        handle={
          <ResizeHandle
            edge="trailing"
            size={widths.panel}
            min={PANEL.min}
            max={panelMax}
            defaultSize={PANEL.size}
            label="Resize side pane"
            onResize={(size) => setPref('editorPanelWidth', size)}
          />
        }
      >
        <SidePane project={project} panel={openPanel ?? lastPanel.current} />
      </SlidingPane>
      <div className={styles.centre}>
        <EditorStage />
        <SlidingPane
          edge="bottom"
          visible={terminalVisible}
          size={terminalHeight}
          handle={
            <ResizeHandle
              edge="top"
              size={terminalHeight}
              min={TERMINAL.min}
              max={terminalMax}
              defaultSize={TERMINAL.size}
              label="Resize terminal"
              onResize={(size) => setPref('editorTerminalHeight', size)}
            />
          }
        >
          <TerminalPane project={project} />
        </SlidingPane>
      </div>
      <SlidingPane
        edge="trailing"
        visible={chatVisible}
        size={widths.chat}
        handle={
          <ResizeHandle
            edge="leading"
            size={widths.chat}
            min={CHAT.min}
            max={chatMax}
            defaultSize={CHAT.size}
            label="Resize chat"
            onResize={(size) => setPref('editorChatWidth', size)}
          />
        }
      >
        <EditorChatPane project={project} />
      </SlidingPane>
    </div>
  )
})

// Behind `memo`, so that dragging a handle lays the panes out without rendering them.

const SidePane = memo(function SidePane({ project, panel }: { project: ProjectState; panel: EditorPanel }) {
  switch (panel) {
    case 'files':
      return <FilesTab />
    case 'search':
      return <SearchPane project={project} search={editors(project).search} />
    case 'changes':
      return <ChangesSidePane project={project} />
  }
})

const EditorStage = memo(function EditorStage() {
  return (
    <div className={styles.stage}>
      <EditorView />
    </div>
  )
})

const TerminalPane = memo(function TerminalPane({ project }: { project: ProjectState }) {
  return <EditorTerminalPanel project={project} />
})

/** The element's size, followed with a `ResizeObserver` (the `GeometryReader`). */
function useElementSize(ref: RefObject<HTMLElement | null>): { width: number; height: number } {
  const [size, setSize] = useState(() => ({ width: window.innerWidth, height: window.innerHeight }))
  useLayoutEffect(() => {
    const element = ref.current
    if (!element) return
    const update = () =>
      setSize((current) =>
        current.width === element.clientWidth && current.height === element.clientHeight ? current : { width: element.clientWidth, height: element.clientHeight },
      )
    update()
    const observer = new ResizeObserver(update)
    observer.observe(element)
    return () => observer.disconnect()
  }, [ref])
  return size
}

/// A pane that slides in from its edge and out again (0.2 s ease-in-out; at
/// once with Reduce Motion): the slot animates its size while the content
/// keeps its own. A hidden pane is unmounted once it is out.
function SlidingPane({ edge, visible, size, handle, children }: { edge: 'leading' | 'trailing' | 'bottom'; visible: boolean; size: number; handle: ReactNode; children: ReactNode }) {
  const reduced = useReducedMotion()
  const [present, setPresent] = useState(visible)
  const [open, setOpen] = useState(visible)
  const [animating, setAnimating] = useState(false)
  const settled = useRef(visible)
  const lastSize = useRef(size)
  if (visible) lastSize.current = size

  useEffect(() => {
    if (settled.current === visible) return
    settled.current = visible
    if (reduced) {
      setPresent(visible)
      setOpen(visible)
      return
    }
    setAnimating(true)
    let frame = 0
    if (visible) {
      setPresent(true)
      // One frame closed, then the transition to the full size.
      frame = requestAnimationFrame(() => {
        frame = requestAnimationFrame(() => setOpen(true))
      })
    } else {
      setOpen(false)
    }
    const timer = window.setTimeout(() => {
      setAnimating(false)
      setOpen(visible)
      setPresent(visible)
    }, PANE_ANIMATION_MS + 50)
    return () => {
      cancelAnimationFrame(frame)
      window.clearTimeout(timer)
    }
  }, [visible, reduced])

  if (!present) return null
  const dimension = edge === 'bottom' ? 'height' : 'width'
  const slot = (
    <div className={[styles.slot, styles[edge], animating ? styles.animating : ''].filter(Boolean).join(' ')} style={{ [dimension]: open ? lastSize.current : 0 }} inert={!visible}>
      <div className={styles.pane} style={{ [dimension]: lastSize.current }}>
        {children}
      </div>
    </div>
  )
  const grip = visible && open ? handle : null
  return edge === 'leading' ? (
    <>
      {slot}
      {grip}
    </>
  ) : (
    <>
      {grip}
      {slot}
    </>
  )
}

// MARK: - Icon rail

/// Files, search and changes at the top, the terminal at the bottom. The
/// icon of the open pane closes it.
const ActivityRail = memo(function ActivityRail({ project }: { project: ProjectState }) {
  const openPanel = useApp((state) => state.editorPanel)
  const terminalVisible = useApp((state) => state.editorTerminalVisible)
  const dirtyCount = useProjectValue(project, (p) => p.dirtyCount, 0)

  const item = (panel: EditorPanel, icon: IconName, label: string, help?: string, badge?: number) => (
    <RailButton
      icon={icon}
      label={label}
      help={help}
      badge={badge}
      isOpen={openPanel === panel}
      isHighlighted={openPanel === panel}
      onClick={() => useApp.getState().setEditorPanel(openPanel === panel ? null : panel)}
    />
  )

  return (
    <div className={styles.rail} role="group" aria-label="Editor panes">
      {item('files', 'files', 'Files')}
      {item('search', 'search', 'Search', `Search in files (${formatShortcut('mod+shift+F')})`)}
      {item('changes', 'changes', 'Changes', undefined, dirtyCount)}
      <span className={styles.railSpacer} />
      <RailButton icon="terminal" label={terminalVisible ? 'Hide terminal' : 'Show terminal'} isOpen={terminalVisible} onClick={() => useApp.getState().toggleEditorTerminal()} />
    </div>
  )
})

interface RailButtonProps {
  icon: IconName
  label: string
  help?: string
  badge?: number
  isOpen: boolean
  isHighlighted?: boolean
  onClick: () => void
}

function RailButton({ icon, label, help, badge = 0, isOpen, isHighlighted = false, onClick }: RailButtonProps) {
  return (
    <Tooltip content={help ?? label}>
      <button
        type="button"
        className={[styles.railButton, isHighlighted ? styles.railHighlighted : ''].filter(Boolean).join(' ')}
        aria-label={badge > 0 ? `${label}, ${badge}` : label}
        aria-pressed={isOpen}
        onClick={onClick}
      >
        <Icon name={icon} size={14} />
        {badge > 0 ? <span className={styles.badge}>{badge > 99 ? '99+' : badge}</span> : null}
      </button>
    </Tooltip>
  )
}

// MARK: - Chat

/// The agent beside the code: the chat's title, which lists the project's
/// recent chats, a button for a new one, and the same chat as in Agent mode.
const EditorChatPane = memo(function EditorChatPane({ project }: { project: ProjectState }) {
  const chat = useApp(selectedChat)
  const title = useApp((state) => selectedChat(state)?.title ?? 'New chat')
  const restoring = useApp((state) => state.restoringSessionId !== null)
  const recent = useCallback(() => recentChats(project), [project])

  return (
    <div className={styles.chat} role="group" aria-label="Chat">
      <div className={styles.chatHeader}>
        <MenuButton items={recent} minWidth={300} help="Recent chats" aria-label={`Chat: ${title}`} className={styles.chatTitle}>
          <span className={styles.chatTitleText}>{title}</span>
          <Icon name="chevronDown" size={10} className={styles.tertiary} />
        </MenuButton>
        <span className={styles.chatSpacer} />
        <IconButton icon="newChat" label="New chat" size={12.5} onClick={() => useApp.getState().newChat()} />
      </div>
      <div className={styles.chatContent}>
        <CompactChatContext.Provider value={true}>
          {chat ? <ChatView key={chat.sessionId} chat={chat} /> : restoring ? <Skeleton.ChatLoading /> : <EmptyChatView project={project} />}
        </CompactChatContext.Provider>
      </div>
    </div>
  )
})

function recentChats(project: ProjectState): MenuItems {
  const app = useApp.getState()
  const chats = [...project.sessions].sort((a, b) => sessionUpdatedDate(b).getTime() - sessionUpdatedDate(a).getTime()).slice(0, 12)
  return [
    chats.length > 0 && { type: 'header', label: 'Recent chats' },
    ...chats.map((chat) => ({
      id: chat.id,
      label: ChatState.clip(chat.title, 40),
      icon: 'chat' as const,
      hint: TranscriptFormat.relative(sessionUpdatedDate(chat)),
      checked: chat.id === app.selectedSessionId,
      onSelect: () => void app.selectSession(chat.id),
    })),
    { type: 'separator' },
    { label: 'Search chats…', icon: 'search', shortcut: 'mod+K', onSelect: () => app.showPalette('all') },
    { label: 'Show in Agent mode', icon: 'openFull', onSelect: () => app.setSidebarItem('chat') },
  ]
}

// MARK: - Status bar

/// Along the bottom of the window: the branch and what the language server or
/// the index says about the code at the cursor; at the right the save state,
/// the position, the indentation and the language.
function EditorStatusBar({ project, workspace }: { project: ProjectState; workspace: EditorWorkspace }) {
  const branch = useProjectValue(project, (p) => p.branch, null)
  const selected = useEditorWorkspace(workspace)?.selected ?? null
  const isText = useDocumentValue(selected, (d) => d.kind === 'text' && !d.loading && d.loadError === null, false)
  return (
    <div className={styles.statusBar} role="group" aria-label="Editor status">
      {branch ? (
        <Tooltip content={`On ${branch}. Show the changes`}>
          <BareButton className={styles.branch} aria-label={`Branch ${branch}`} onClick={() => useApp.getState().setEditorPanel('changes')}>
            <Icon name="branch" size={10} className={styles.tertiary} />
            <MiddleTruncate natural maxWidth={220} text={branch} />
          </BareButton>
        </Tooltip>
      ) : null}
      {selected && isText ? <DocumentStatus project={project} document={selected} /> : null}
    </div>
  )
}

/** The part that follows the cursor. */
function DocumentStatus({ project, document }: { project: ProjectState; document: EditorDocument }) {
  useEditorDocument(document)
  const { errorCount, warningCount, cursorHover, cursorSymbol, languageName, lspServer } = document
  const summary = problemsSummary(errorCount, warningCount)
  const language = languageName ? languageName.charAt(0).toUpperCase() + languageName.slice(1) : languageDisplayName(document.language)
  return (
    <>
      {summary ? (
        <Tooltip content={summary}>
          <span className={styles.problems} role="img" aria-label={summary}>
            {errorCount > 0 ? (
              <span className={styles.problem}>
                <Icon name="failed" size={10} className={styles.error} />
                {errorCount}
              </span>
            ) : null}
            {warningCount > 0 ? (
              <span className={styles.problem}>
                <Icon name="warning" size={10} className={styles.warning} />
                {warningCount}
              </span>
            ) : null}
          </span>
        </Tooltip>
      ) : null}
      {cursorHover !== null ? (
        <Tooltip content={cursorHover}>
          <span className={styles.symbol}>{cursorHover}</span>
        </Tooltip>
      ) : cursorSymbol !== null ? (
        <Tooltip content={`${cursorSymbol.path}:${cursorSymbol.line}\nGo to the definition of ${cursorSymbol.name} (also ${modLabel}-click it)`}>
          <BareButton
            className={styles.symbol}
            aria-label={`Go to the definition of ${cursorSymbol.name}`}
            onClick={() => openInEditor(cursorSymbol.path, project, cursorSymbol.line)}
          >
            {cursorSymbol.signature ?? `${cursorSymbol.kind} ${cursorSymbol.name}`}
          </BareButton>
        </Tooltip>
      ) : null}
      <span className={styles.statusSpacer} />
      {document.saving ? (
        <span className={styles.tertiary}>Saving…</span>
      ) : document.isDirty && !document.truncated ? (
        <Tooltip content="Save" shortcut="mod+S">
          <BareButton className={styles.tertiary} aria-label={`Unsaved, save ${document.name}`} onClick={() => void save(document, project)}>
            Unsaved
          </BareButton>
        </Tooltip>
      ) : null}
      <span className={styles.position}>{`Ln ${document.cursorLine}, Col ${document.cursorColumn}`}</span>
      <span>{document.indentation}</span>
      <Tooltip content={lspServer !== null ? `Completion, hover and problems from ${lspServer.split(/[\\/]/).pop() ?? lspServer}` : 'Completion from the project’s index'}>
        <span>{language}</span>
      </Tooltip>
    </>
  )
}

/** "2 errors, 1 warning"; empty for none. */
function problemsSummary(errors: number, warnings: number): string {
  const parts: string[] = []
  if (errors > 0) parts.push(`${errors} error${errors === 1 ? '' : 's'}`)
  if (warnings > 0) parts.push(`${warnings} warning${warnings === 1 ? '' : 's'}`)
  return parts.join(', ')
}
