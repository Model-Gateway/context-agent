// Port of apps/macos/ContextAgent/Views/Palette/CommandPalette.swift: the
// mod+K command palette, a floating 560 px panel over the window with a
// search field, "Chats" (titles plus the project's task objectives /
// summaries from `ProjectState.tasks`, matched snippet, relative time) and
// "Actions" (New chat, New chat in a worktree, Open project…, Switch model…,
// Find in files…, Rebuild index, Toggle inspector, Run doctor, Settings…). ↑↓ move, Return
// activates, Esc closes; Esc and Return never reach the composer.
//
// With a project selected and a query of two characters or more it also
// searches the project's files: "Files" (names, `files/search`) and "Code"
// (lines containing the query, `files/grep`), asked 150 ms after the last
// keystroke; a row opens the file in the Editor tab, a code row at its line
// with the match selected. `paletteMode` says what the palette is for:
// `all` (mod+K, the top bar's field: Chats, Actions, Files, Code) or `files`
// (Find in Files, mod+shift+F: Code, Files, Chats, Actions, more code
// matches, and a panel 640 px wide so lines of code get more room).
//
// Windows has no menu bar (and the macOS build keeps Tauri's default menu),
// so the commands the Swift app offers only in its menus follow Swift's
// eight actions here: Find in chat, Copy transcript as Markdown, Export chat
// as Markdown… (File), Toggle auto save (File → Auto Save), Toggle sidebar
// (View), Go to Welcome / Projects / Apps (Go), one "Open <name>" per recent
// project and Clear recent projects (File → Open Recent), and Check for
// updates… (Context → Check for Updates…, only in builds that update
// themselves). They run the same commands as the shortcuts and menus
// (state/keys.ts).

import { memo, useCallback, useEffect, useId, useLayoutEffect, useMemo, useRef, useState, type MouseEvent } from 'react'
import { createPortal } from 'react-dom'
import { fileMatchId, sessionUpdatedDate, type FileMatch, type TaskSummary } from '../../backend/types'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { Chip } from '../../components/Chip'
import { Kbd } from '../../components/Kbd'
import { useFocusTrap, useOverlay } from '../../components/overlays'
import { isMac } from '../../components/platform'
import { ModelCatalog } from '../../models/modelCatalog'
import { getPref, usePref } from '../../models/preferences'
import { abbreviatedPath, recentProjectId, sortedRecentProjects, type RecentProject } from '../../models/recentProject'
import { TranscriptFormat } from '../../models/transcript'
import { useApp, type PaletteMode } from '../../state/app'
import { ChatState } from '../../state/chat'
import { openInEditor, setEditorAutoSave } from '../../state/editor'
import { clearRecentProjects, copyTranscript, exportChatAsMarkdown, findInChat, findInFiles } from '../../state/keys'
import type { ProjectState } from '../../state/project'
import { isEditorMode, projectById, selectedChat, selectedProject, useAppVersion } from '../../state/selectors'
import { checkForUpdates, useUpdater } from '../../state/updater'
import { newWorktreeChat } from '../../state/worktrees'
import { Icon, type IconName } from '../../theme/icons'
import styles from './CommandPalette.module.css'

/** `.transition(.opacity)` with `.easeOut(duration: 0.15)` on show and hide. */
const FADE_MS = 150

/**
 * `CommandPalette` (Views/Palette/CommandPalette.swift): shown while
 * `paletteVisible`, over the whole window (portalled into the document
 * body). Each opening starts with an empty query, or with `paletteSeed`
 * (the text Find in Files was pressed on).
 */
export function CommandPalette() {
  const visible = useApp((state) => state.paletteVisible)
  const [mounted, setMounted] = useState(visible)
  const [leaving, setLeaving] = useState(false)
  /** Bumped by every opening, so a palette reopened while it fades out starts afresh. */
  const [generation, setGeneration] = useState(0)
  const wasVisible = useRef(visible)

  useEffect(() => {
    const opened = visible && !wasVisible.current
    wasVisible.current = visible
    if (visible) {
      if (opened) setGeneration((value) => value + 1)
      setMounted(true)
      setLeaving(false)
      return
    }
    if (!mounted) return
    setLeaving(true)
    const timer = window.setTimeout(() => {
      setMounted(false)
      setLeaving(false)
    }, FADE_MS)
    return () => window.clearTimeout(timer)
  }, [visible, mounted])

  if (!mounted || typeof document === 'undefined') return null
  return createPortal(<PaletteOverlay key={generation} active={visible && !leaving} leaving={leaving} />, document.body)
}

// MARK: - Rows

/** `PaletteAction`, then the menu-only commands (see the file comment). */
type PaletteAction =
  | 'newChat'
  | 'newWorktree'
  | 'openProject'
  | 'openRemoteProject'
  | 'switchModel'
  | 'findInFiles'
  | 'rebuildIndex'
  | 'toggleInspector'
  | 'runDoctor'
  | 'settings'
  | 'checkForUpdates'
  | 'findInChat'
  | 'copyTranscript'
  | 'exportChat'
  | 'toggleAutoSave'
  | 'toggleSidebar'
  | 'goWelcome'
  | 'goProjects'
  | 'goApps'

const PALETTE_ACTIONS: readonly PaletteAction[] = [
  'newChat',
  'newWorktree',
  'openProject',
  'openRemoteProject',
  'switchModel',
  'findInFiles',
  'rebuildIndex',
  'toggleInspector',
  'runDoctor',
  'settings',
  'checkForUpdates',
  'findInChat',
  'copyTranscript',
  'exportChat',
  'toggleAutoSave',
  'toggleSidebar',
  'goWelcome',
  'goProjects',
  'goApps',
]

interface ActionInfo {
  title: string
  detail: string
  /** Spelled with `mod` for `Kbd` (Ctrl+Shift+N off macOS). */
  shortcut: string | null
  /** The Swift string verbatim ("⌘⇧N"), shown on macOS. */
  macShortcut: string | null
  icon: IconName
  needsProject: boolean
  /** Needs a selected chat (the Swift commands toast "Select a chat…" without one). */
  needsChat?: boolean
  /** Only in builds that update themselves (`Updater.isAvailable`). */
  needsUpdater?: boolean
}

const ACTION_INFO: Record<PaletteAction, ActionInfo> = {
  newChat: { title: 'New chat', detail: 'Start an empty chat in the selected project', shortcut: 'mod+N', macShortcut: '⌘N', icon: 'newChat', needsProject: true },
  newWorktree: { title: 'New chat in a worktree', detail: 'A second checkout of the repository, so tasks run side by side', shortcut: 'mod+shift+N', macShortcut: '⌘⇧N', icon: 'worktree', needsProject: true },
  openProject: { title: 'Open project…', detail: 'Choose a repository folder', shortcut: 'mod+O', macShortcut: '⌘O', icon: 'projects', needsProject: false },
  openRemoteProject: { title: 'Open project on remote host…', detail: 'Browse a folder on an SSH host configured in Settings', shortcut: 'mod+shift+O', macShortcut: '⌘⇧O', icon: 'remoteHost', needsProject: false },
  switchModel: { title: 'Switch model…', detail: "Pick the project's model", shortcut: 'mod+shift+M', macShortcut: '⌘⇧M', icon: 'model', needsProject: true },
  findInFiles: { title: 'Find in files…', detail: "Search the text of the project's files", shortcut: 'mod+shift+F', macShortcut: '⌘⇧F', icon: 'search', needsProject: true },
  rebuildIndex: { title: 'Rebuild index', detail: 'Re-index the repository from scratch', shortcut: 'mod+shift+R', macShortcut: '⌘⇧R', icon: 'refresh', needsProject: true },
  toggleInspector: { title: 'Toggle inspector', detail: 'Show or hide the Run / Log pane', shortcut: 'mod+shift+I', macShortcut: '⌘⇧I', icon: 'inspector', needsProject: false },
  runDoctor: { title: 'Run doctor', detail: 'Check configuration, repository and provider', shortcut: null, macShortcut: null, icon: 'doctor', needsProject: true },
  settings: { title: 'Settings…', detail: 'General, Model, Permissions, Pricing, Appearance', shortcut: 'mod+,', macShortcut: '⌘,', icon: 'settings', needsProject: false },
  checkForUpdates: { title: 'Check for updates…', detail: 'Look for a new release of Context on GitHub', shortcut: null, macShortcut: null, icon: 'refresh', needsProject: false, needsUpdater: true },
  findInChat: { title: 'Find in chat', detail: 'Search the messages of the selected chat', shortcut: 'mod+F', macShortcut: '⌘F', icon: 'search', needsProject: true, needsChat: true },
  copyTranscript: { title: 'Copy transcript as Markdown', detail: 'The whole chat on the clipboard', shortcut: 'mod+shift+C', macShortcut: '⌘⇧C', icon: 'copy', needsProject: true, needsChat: true },
  exportChat: { title: 'Export chat as Markdown…', detail: 'Save the whole chat as a Markdown file', shortcut: null, macShortcut: null, icon: 'docDown', needsProject: true, needsChat: true },
  toggleAutoSave: { title: 'Toggle auto save', detail: 'Write an edited file a second after you stop typing', shortcut: null, macShortcut: null, icon: 'save', needsProject: false },
  toggleSidebar: { title: 'Toggle sidebar', detail: 'Show or hide the projects and chats', shortcut: isMac ? 'mod+ctrl+S' : 'mod+alt+S', macShortcut: '⌃⌘S', icon: 'sidebarLeft', needsProject: false },
  goWelcome: { title: 'Go to Welcome', detail: 'The start page with your recent projects', shortcut: null, macShortcut: null, icon: 'welcome', needsProject: false },
  goProjects: { title: 'Go to Projects', detail: 'Every project you have opened', shortcut: null, macShortcut: null, icon: 'projects', needsProject: false },
  goApps: { title: 'Go to Apps', detail: 'Connect apps and MCP servers', shortcut: null, macShortcut: null, icon: 'apps', needsProject: false },
}

/** Recent projects listed while the query is empty; a query searches all of them. */
const RECENTS_SHOWN = 5

type PaletteSection = 'chats' | 'actions' | 'files' | 'code'

const SECTION_TITLES: Record<PaletteSection, string> = { chats: 'Chats', actions: 'Actions', files: 'Files', code: 'Code' }

function sectionTitle(section: PaletteSection): string {
  return SECTION_TITLES[section]
}

/** The order of the sections: Find in Files puts the code matches on top. */
const SECTION_ORDER: Record<PaletteMode, readonly PaletteSection[]> = {
  all: ['chats', 'actions', 'files', 'code'],
  files: ['code', 'files', 'chats', 'actions'],
}

/** `files/search` names asked for, and shown once `namedFiles` has picked. */
const FILE_NAME_REQUEST = 8
const FILE_NAME_LIMIT = 5

/** `files/grep`'s `limit` and `per_file`: a taste beside chats and actions, a page of them for Find in Files. */
const GREP_LIMITS: Record<PaletteMode, { limit: number; perFile: number }> = {
  all: { limit: 12, perFile: 3 },
  files: { limit: 60, perFile: 5 },
}

/** The files are searched this long after the last keystroke. */
const SEARCH_DEBOUNCE_MS = 150

/// `files/search` also returns paths that merely hold the query's characters
/// in order, which suits `@` completion; next to matching code only files
/// named like the query belong: it is part of the path, or its characters
/// run through the file name.
function namedFiles(paths: readonly string[], query: string): string[] {
  const needle = query.toLowerCase()
  return paths.filter((path) => path.toLowerCase().includes(needle) || ModelCatalog.fuzzyMatch(query, fileName(path)) !== null).slice(0, FILE_NAME_LIMIT)
}

/** Whether `needle` (trimmed) is enough to search files with: two characters that are not spaces. */
function searchesFiles(needle: string): boolean {
  return needle.replace(/\s/gu, '').length >= 2
}

type PaletteKind =
  | { kind: 'chat'; projectId: string; sessionId: string }
  | { kind: 'action'; action: PaletteAction }
  /** File → Open Recent → <name>. */
  | { kind: 'recent'; recent: RecentProject }
  /** File → Open Recent → Clear Menu. */
  | { kind: 'clearRecents' }
  /** A file whose name matches: opens in the Editor tab. */
  | { kind: 'file'; projectId: string; path: string }
  /** A line that contains the query: opens in the Editor tab with the match selected. */
  | { kind: 'match'; projectId: string; match: FileMatch }

/** `PaletteRow`. */
interface PaletteRow {
  id: string
  section: PaletteSection
  title: string
  snippet: string | null
  /** A shortcut (`Kbd`) for actions, plain caption text otherwise. */
  trailing: string | null
  /** Swift's verbatim shortcut text, shown on macOS instead of `trailing`'s formatted one. */
  macTrailing?: string | null
  /** Plain caption text at the right of an action ("On" / "Off"). */
  trailingText?: string | null
  subtitle: string | null
  /// The folder of a file or code row (none for a file at the root): at the
  /// right of a file row, at the right end of a code row's title line.
  directory?: string | null
  /** The matched range of a code row's `snippet` (UTF-16 offsets): the snippet is set in the monospace font. */
  highlight?: { start: number; end: number } | null
  icon: IconName
  kind: PaletteKind
}

// MARK: - Overlay

/// `results.count * 46 + sections * 26 + 16`, up to 420: the list hugs its
/// rows, then scrolls. A row without a second line counts 39.
function listHeight(results: PaletteRow[]): number {
  const sections = new Set(results.map((row) => row.section)).size
  const rows = results.reduce((sum, row) => sum + (row.snippet === null ? 39 : 46), 0)
  return Math.min(420, rows + sections * 26 + 16)
}

// MARK: - File search

/** What `files/search` and `files/grep` answered for one project. */
interface FoundInFiles {
  projectId: string
  files: string[]
  matches: FileMatch[]
  truncated: boolean
}

/// The Files and Code rows' data: asks the project's backend for `needle`
/// `SEARCH_DEBOUNCE_MS` after it last changed, and drops an answer that is
/// no longer the latest question (the query, mode or project changed, the
/// palette closed). `found` keeps the previous answer until the next one
/// arrives, so the rows do not blink per keystroke; `reset` forgets it (the
/// query got too short). `searching` is true from the keystroke until the
/// answer to it.
function useFileSearch(project: ProjectState | null, needle: string, mode: PaletteMode, active: boolean): { found: FoundInFiles | null; searching: boolean; reset: () => void } {
  const [found, setFound] = useState<FoundInFiles | null>(null)
  /** The question the last answer was for. */
  const [answered, setAnswered] = useState<string | null>(null)
  const question = active && project !== null && searchesFiles(needle) ? `${project.id}\n${mode}\n${needle}` : null

  useEffect(() => {
    if (question === null || project === null) return
    let stale = false
    const timer = window.setTimeout(() => {
      const projectId = project.id
      // A failed search (a backend without `files/grep`, a closed project) is an empty one.
      const names = project.backend.filesSearch(projectId, needle, FILE_NAME_REQUEST).catch((): string[] => [])
      const lines = project.backend.filesGrep(projectId, needle, GREP_LIMITS[mode]).catch(() => ({ matches: [] as FileMatch[], truncated: false }))
      void Promise.all([names, lines]).then(([files, grep]) => {
        if (stale) return
        setFound({ projectId, files: namedFiles(files, needle), matches: grep.matches, truncated: grep.truncated })
        setAnswered(question)
      })
    }, SEARCH_DEBOUNCE_MS)
    return () => {
      stale = true
      window.clearTimeout(timer)
    }
    // `question` stands for the project, the mode and the needle.
  }, [question])

  const reset = useCallback(() => {
    setFound(null)
    setAnswered(null)
  }, [])

  return {
    // Another project's rows are never shown, and none below two characters.
    found: question !== null && found !== null && found.projectId === project?.id ? found : null,
    searching: question !== null && answered !== question,
    reset,
  }
}

/// The dimmed window and the panel. `active` is false while it fades out:
/// it no longer takes keys, focus or clicks then.
function PaletteOverlay({ active, leaving }: { active: boolean; leaving: boolean }) {
  const version = useAppVersion()
  const mode = useApp((state) => state.paletteMode)
  const project = useApp(selectedProject)
  const [query, setQuery] = useState(() => useApp.getState().paletteSeed ?? '')
  /// The selected row: its index, pinned to the row (`id`) once ↑↓ or the
  /// pointer chose it, so rows arriving above it do not move the selection
  /// off it. A query or mode change starts over at the first row.
  const [chosen, setChosen] = useState<{ index: number; id: string | null; mode: PaletteMode }>({ index: 0, id: null, mode })
  /** Bumped by ↑↓ and typing; only these scroll the selection into view (hover selects without scrolling). */
  const [scrollRequest, setScrollRequest] = useState(0)
  /** Screen location of the last hover that changed the selection; a hover at the same spot comes from rows scrolling under a still cursor. */
  const lastHoverLocation = useRef<{ x: number; y: number } | null>(null)
  const overlayRef = useRef<HTMLDivElement>(null)
  const panelRef = useRef<HTMLDivElement>(null)
  const inputRef = useRef<HTMLInputElement>(null)
  const listRef = useRef<HTMLDivElement>(null)
  const listId = useId()

  const { found, searching, reset: resetFileSearch } = useFileSearch(project, trimmed(query), mode, active)

  // Every store change re-runs the search (`version` is the store's change
  // signal); the recents and auto save live in the preferences.
  const recents = usePref('recents')
  const autoSave = usePref('editorAutoSave')
  const results = useMemo(() => paletteResults(query, mode, found), [query, mode, found, version, recents, autoSave])
  const resultsRef = useRef(results)
  useLayoutEffect(() => {
    resultsRef.current = results
  })

  const pinnedIndex = chosen.mode === mode && chosen.id !== null ? results.findIndex((row) => row.id === chosen.id) : -1
  const selection = pinnedIndex >= 0 ? pinnedIndex : chosen.mode === mode ? Math.max(0, Math.min(chosen.index, results.length - 1)) : 0

  // The whole layer is the overlay, so a press on the dimmed window is not an
  // "outside" press (that would close on pointer-down and let the click
  // land on whatever is beneath); the backdrop closes on click instead.
  useOverlay({ open: active, ref: overlayRef, onDismiss: close })
  useFocusTrap({ open: active, ref: panelRef, initialFocus: inputRef, returnFocus: false })

  // `.onChange(of: scrollRequest)`: the selected row into view, scrolling as little as possible.
  useLayoutEffect(() => {
    if (scrollRequest === 0) return
    const row = results[selection]
    if (!row) return
    panelRef.current?.querySelector<HTMLElement>(`[data-row-id="${CSS.escape(row.id)}"]`)?.scrollIntoView({ block: 'nearest' })
    // Only a new request scrolls; `results` / `selection` changes alone do not.
  }, [scrollRequest])

  // The other mode orders the sections differently: back to the top of the list.
  useLayoutEffect(() => {
    if (listRef.current) listRef.current.scrollTop = 0
  }, [mode])

  // A seeded query (Find in Files on a selection) starts selected, so typing replaces it.
  useEffect(() => {
    if (query.length === 0) return
    const handle = requestAnimationFrame(() => inputRef.current?.select())
    return () => cancelAnimationFrame(handle)
    // Once, for the query the palette opened with.
  }, [])

  const updateQuery = useCallback(
    (value: string) => {
      setQuery(value)
      setChosen({ index: 0, id: null, mode: useApp.getState().paletteMode })
      setScrollRequest((count) => count + 1)
      // Below two characters there is nothing to search: the Files and Code rows go.
      if (!searchesFiles(trimmed(value))) resetFileSearch()
    },
    [resetFileSearch],
  )

  const move = (delta: number) => {
    const count = results.length
    if (count === 0) return
    const index = (((selection + delta) % count) + count) % count
    setChosen({ index, id: results[index]?.id ?? null, mode })
    setScrollRequest((value) => value + 1)
  }

  const selected = (): PaletteRow | null => results[selection] ?? results[0] ?? null

  // The field's keys (`.onKeyPress(.downArrow / .upArrow / .escape)`,
  // `.onSubmit`). A native listener on the field itself: the focus trap stops
  // Return and Esc at the panel, before they would reach React's listener on
  // the portal's container, so a React `onKeyDown` would never see them.
  const onKeyDown = (event: KeyboardEvent) => {
    if (event.key === 'ArrowDown') {
      event.preventDefault()
      move(1)
    } else if (event.key === 'ArrowUp') {
      event.preventDefault()
      move(-1)
    } else if (event.key === 'Enter' && !event.isComposing && event.keyCode !== 229) {
      event.preventDefault()
      event.stopPropagation()
      // Find in Files: Return waits for the code matches of what was typed,
      // so it cannot open a chat row a moment before they arrive above it.
      if (mode === 'files' && searching) return
      activateRow(selected())
    } else if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      close()
    }
  }
  const keyHandler = useRef(onKeyDown)
  useLayoutEffect(() => {
    keyHandler.current = onKeyDown
  })
  useEffect(() => {
    const input = inputRef.current
    if (!input) return
    const listener = (event: KeyboardEvent) => keyHandler.current(event)
    input.addEventListener('keydown', listener)
    return () => input.removeEventListener('keydown', listener)
  }, [])

  const hover = useCallback((index: number, event: MouseEvent<HTMLDivElement>) => {
    const location = { x: event.screenX, y: event.screenY }
    const last = lastHoverLocation.current
    if (last !== null && last.x === location.x && last.y === location.y) return
    lastHoverLocation.current = location
    setChosen({ index, id: resultsRef.current[index]?.id ?? null, mode: useApp.getState().paletteMode })
  }, [])

  /// A row's action. "Find in files…" turns this palette into Find in Files
  /// and keeps it open, with an empty query (what was typed found the
  /// action); the editor has a Search pane for it instead.
  const activateRow = useCallback(
    (row: PaletteRow | null) => {
      if (row !== null && row.kind.kind === 'action' && row.kind.action === 'findInFiles' && !isEditorMode(useApp.getState())) {
        useApp.getState().setPaletteMode('files')
        updateQuery('')
        inputRef.current?.focus()
        return
      }
      activate(row)
    },
    [updateQuery],
  )

  const trimmedForMessage = query.replace(/^[\s]+|[\s]+$/g, '')
  const codeCount = results.reduce((count, row) => count + (row.section === 'code' ? 1 : 0), 0)
  const status = mode === 'files' && project === null ? 'Open a project to search its files' : codeCount > 0 ? matchCountLabel(codeCount, found?.truncated ?? false) : null
  const placeholder = mode === 'files' ? 'Find in files…' : 'Search chats, files and actions…'
  const groups = groupBySection(results)
  const activeRow = results[selection]

  return (
    <div ref={overlayRef} className={[styles.overlay, leaving ? styles.leaving : ''].filter(Boolean).join(' ')} role="presentation" aria-hidden={active ? undefined : true}>
      <div className={styles.backdrop} onClick={close} aria-hidden="true" />
      <div ref={panelRef} className={[styles.panel, mode === 'files' ? styles.panelFiles : ''].filter(Boolean).join(' ')} role="dialog" aria-label="Command palette" tabIndex={-1}>
        <div className={styles.searchRow}>
          <Icon name="search" size={14} className={styles.searchIcon} />
          <input
            ref={inputRef}
            type="text"
            className={styles.searchInput}
            placeholder={placeholder}
            aria-label={placeholder.replace(/…$/, '')}
            role="combobox"
            aria-expanded={results.length > 0}
            aria-controls={listId}
            aria-activedescendant={activeRow ? optionId(listId, activeRow.id) : undefined}
            aria-autocomplete="list"
            autoComplete="off"
            autoCorrect="off"
            autoCapitalize="off"
            spellCheck={false}
            value={query}
            onChange={(event) => updateQuery(event.target.value)}
          />
          {query.length > 0 ? (
            <button
              type="button"
              className={styles.clearButton}
              aria-label="Clear search"
              onClick={() => {
                updateQuery('')
                inputRef.current?.focus()
              }}
            >
              <Icon name="clear" size={13} />
            </button>
          ) : null}
          <Kbd>{isMac ? 'esc' : 'Esc'}</Kbd>
        </div>
        <div className={styles.divider} aria-hidden="true" />
        {results.length === 0 ? (
          // The files are still being searched: not "no match" yet.
          <div className={styles.noResults}>{searching ? 'Searching…' : `No chats, files or actions match “${trimmedForMessage}”`}</div>
        ) : (
          <div ref={listRef} id={listId} className={styles.list} style={{ height: listHeight(results) }} role="listbox" aria-label="Chats, files and actions">
            <div className={styles.listContent}>
              {groups.map((group) => (
                <div key={group.section} className={styles.group} role="group" aria-labelledby={`${listId}-${group.section}`}>
                  <div id={`${listId}-${group.section}`} className={styles.sectionHeader} role="presentation">
                    {sectionTitle(group.section)}
                  </div>
                  {group.rows.map(({ row, index }) => (
                    <PaletteRowView
                      key={row.id}
                      id={optionId(listId, row.id)}
                      row={row}
                      index={index}
                      isSelected={index === selection}
                      onHover={hover}
                      onActivate={activateRow}
                    />
                  ))}
                </div>
              ))}
            </div>
          </div>
        )}
        <div className={styles.footer}>
          <span className={styles.hints} aria-hidden="true">
            <Hint keys="↑↓" label="navigate" />
            <Hint keys={isMac ? '↩' : 'Enter'} label="open" />
            <Hint keys={isMac ? 'esc' : 'Esc'} label="close" />
          </span>
          <span className={styles.rowSpacer} />
          <span className={styles.status} role="status">
            {searching ? (
              <>
                <BrailleSpinner size={10} tint="var(--text-tertiary)" />
                Searching…
              </>
            ) : (
              status
            )}
          </span>
        </div>
      </div>
    </div>
  )
}

/** The footer's count of code rows: "12 matches in files", "First 60 matches in files" when the search stopped at its limit. */
function matchCountLabel(count: number, truncated: boolean): string {
  if (truncated) return `First ${count} matches in files`
  return count === 1 ? '1 match in files' : `${count} matches in files`
}

function optionId(listId: string, rowId: string): string {
  return `${listId}-${rowId.replace(/[^A-Za-z0-9_-]/g, '_')}`
}

/** The rows of each section in order, with their index in the flat list. */
function groupBySection(results: PaletteRow[]): { section: PaletteSection; rows: { row: PaletteRow; index: number }[] }[] {
  const groups: { section: PaletteSection; rows: { row: PaletteRow; index: number }[] }[] = []
  results.forEach((row, index) => {
    const last = groups[groups.length - 1]
    if (last && last.section === row.section) last.rows.push({ row, index })
    else groups.push({ section: row.section, rows: [{ row, index }] })
  })
  return groups
}

function Hint({ keys, label }: { keys: string; label: string }) {
  return (
    <span className={styles.hint}>
      <Kbd>{keys}</Kbd>
      <span className={styles.hintLabel}>{label}</span>
    </span>
  )
}

/// `PaletteRowView`: a 24 px icon tile, the title (with the project chip when
/// several projects are open) over the snippet, and the relative time, the
/// action's shortcut or a file's folder at the right; `surfaceRaised` while
/// selected. A code row's snippet is the matching line in the monospace font
/// with the match emphasised; it runs the width of the row, so the row's
/// folder sits at the end of the title's line instead of beside both.
const PaletteRowView = memo(function PaletteRowView({
  id,
  row,
  index,
  isSelected,
  onHover,
  onActivate,
}: {
  id: string
  row: PaletteRow
  index: number
  isSelected: boolean
  onHover: (index: number, event: MouseEvent<HTMLDivElement>) => void
  onActivate: (row: PaletteRow) => void
}) {
  const isCode = row.highlight != null
  return (
    <div
      id={id}
      data-row-id={row.id}
      role="option"
      aria-selected={isSelected}
      aria-label={row.snippet !== null ? `${row.title}. ${row.snippet}` : row.title}
      className={[styles.row, isSelected ? styles.rowSelected : ''].filter(Boolean).join(' ')}
      onMouseEnter={(event) => onHover(index, event)}
      onMouseDown={(event) => event.preventDefault()}
      onClick={() => onActivate(row)}
    >
      <span className={[styles.rowIcon, isSelected ? styles.rowIconSelected : ''].filter(Boolean).join(' ')} aria-hidden="true">
        <Icon name={row.icon} size={13} />
      </span>
      <span className={[styles.rowText, isCode ? styles.rowTextWide : ''].filter(Boolean).join(' ')}>
        <span className={styles.rowTitleLine}>
          <span className={styles.rowTitle}>{row.title}</span>
          {row.subtitle !== null ? <Chip icon="folder">{row.subtitle}</Chip> : null}
          {isCode && row.directory ? <Folder path={row.directory} /> : null}
        </span>
        {row.snippet === null ? null : row.highlight ? (
          <CodeSnippet text={row.snippet} start={row.highlight.start} end={row.highlight.end} />
        ) : (
          <span className={styles.rowSnippet}>{row.snippet}</span>
        )}
      </span>
      {isCode ? null : (
        <>
          {row.directory ? <Folder path={row.directory} /> : <span className={styles.rowSpacer} />}
          {row.trailingText ? <span className={styles.rowTrailing}>{row.trailingText}</span> : null}
          {row.trailing !== null ? (
            row.kind.kind === 'chat' ? (
              <span className={styles.rowTrailing}>{row.trailing}</span>
            ) : isMac && row.macTrailing ? (
              <Kbd>{row.macTrailing}</Kbd>
            ) : (
              <Kbd shortcut={row.trailing} />
            )
          ) : null}
        </>
      )}
    </div>
  )
}, sameRowProps)

/** Left-to-right mark: keeps a path's own order inside the right-to-left box that cuts it at its head. */
const LRM = '\u200e'

/// The folder of a file, one line at the right end of what is left of its
/// line (it is the flexible gap too), cut at its head when long (the end
/// says more): the box runs right to left, so the ellipsis lands on the left.
function Folder({ path }: { path: string }) {
  return <span className={styles.rowDirectory}>{`${LRM}${path}${LRM}`}</span>
}

/// The matching line of a code row: `text` as the backend clipped it, with
/// `start ..< end` (UTF-16 offsets) emphasised.
function CodeSnippet({ text, start, end }: { text: string; start: number; end: number }) {
  const from = Math.max(0, Math.min(start, text.length))
  const to = Math.max(from, Math.min(end, text.length))
  return (
    <span className={[styles.rowSnippet, styles.rowCode].join(' ')}>
      {text.slice(0, from)}
      <span className={styles.rowMatch}>{text.slice(from, to)}</span>
      {text.slice(to)}
    </span>
  )
}

/** Rows are rebuilt on every search; a row re-renders only when what it shows changes. */
function sameRowProps(
  a: { id: string; row: PaletteRow; index: number; isSelected: boolean; onHover: unknown; onActivate: unknown },
  b: { id: string; row: PaletteRow; index: number; isSelected: boolean; onHover: unknown; onActivate: unknown },
): boolean {
  return (
    a.id === b.id &&
    a.index === b.index &&
    a.isSelected === b.isSelected &&
    a.onHover === b.onHover &&
    a.onActivate === b.onActivate &&
    a.row.title === b.row.title &&
    a.row.snippet === b.row.snippet &&
    a.row.trailing === b.row.trailing &&
    a.row.macTrailing === b.row.macTrailing &&
    a.row.trailingText === b.row.trailingText &&
    a.row.subtitle === b.row.subtitle &&
    (a.row.directory ?? null) === (b.row.directory ?? null) &&
    (a.row.highlight?.start ?? -1) === (b.row.highlight?.start ?? -1) &&
    (a.row.highlight?.end ?? -1) === (b.row.highlight?.end ?? -1) &&
    a.row.icon === b.row.icon &&
    sameKind(a.row.kind, b.row.kind)
  )
}

function sameKind(a: PaletteKind, b: PaletteKind): boolean {
  if (a.kind === 'chat' && b.kind === 'chat') return a.projectId === b.projectId && a.sessionId === b.sessionId
  if (a.kind === 'action' && b.kind === 'action') return a.action === b.action
  if (a.kind === 'recent' && b.kind === 'recent') return recentProjectId(a.recent) === recentProjectId(b.recent)
  if (a.kind === 'file' && b.kind === 'file') return a.projectId === b.projectId && a.path === b.path
  if (a.kind === 'match' && b.kind === 'match') {
    return a.projectId === b.projectId && a.match.path === b.match.path && a.match.line === b.match.line && a.match.column === b.match.column && a.match.length === b.match.length
  }
  return a.kind === 'clearRecents' && b.kind === 'clearRecents'
}

// MARK: - Activation

/** `close()`: hides the palette and gives the composer its focus back. */
function close(): void {
  const state = useApp.getState()
  state.setPaletteVisible(false)
  state.focusComposer()
}

function activate(row: PaletteRow | null): void {
  if (!row) return
  close()
  const state = useApp.getState()
  const kind = row.kind
  switch (kind.kind) {
    case 'chat':
      state.selectProject(kind.projectId, false)
      void state.selectSession(kind.sessionId)
      return
    case 'action':
      run(kind.action)
      return
    case 'recent':
      void state.openRecent(kind.recent)
      return
    case 'clearRecents':
      clearRecentProjects()
      return
    case 'file': {
      const project = projectById(state, kind.projectId)
      if (project) openInEditor(kind.path, project)
      return
    }
    case 'match': {
      const project = projectById(state, kind.projectId)
      if (project) openInEditor(kind.match.path, project, kind.match.line, { column: kind.match.column, length: kind.match.length })
      return
    }
  }
}

function run(action: PaletteAction): void {
  const state = useApp.getState()
  switch (action) {
    case 'newChat':
      state.newChat()
      return
    case 'newWorktree':
      newWorktreeChat()
      return
    case 'openProject':
      void state.chooseProject()
      return
    case 'openRemoteProject':
      state.chooseRemoteProject()
      return
    case 'switchModel':
      if (!state.modelPickerVisible) state.toggleModelPicker()
      return
    case 'rebuildIndex':
      void state.rebuildIndex()
      return
    case 'toggleInspector':
      state.toggleRightPane()
      return
    case 'runDoctor':
      if (state.projects.some((project) => project.id === state.selectedProjectId)) state.setSidebarItem('project')
      void state.runDoctor(false)
      return
    case 'settings':
      state.openSettings()
      return
    case 'checkForUpdates':
      void checkForUpdates()
      return
    case 'findInChat':
      findInChat()
      return
    case 'findInFiles':
      findInFiles()
      return
    case 'copyTranscript':
      copyTranscript()
      return
    case 'exportChat':
      void exportChatAsMarkdown()
      return
    case 'toggleAutoSave':
      setEditorAutoSave(!getPref('editorAutoSave'))
      return
    case 'toggleSidebar':
      state.toggleLeftPane()
      return
    case 'goWelcome':
      state.setSidebarItem('welcome')
      return
    case 'goProjects':
      state.setSidebarItem('projects')
      return
    case 'goApps':
      state.setSidebarItem('apps')
      return
  }
}

// MARK: - Results

/** `query.trimmingCharacters(in: .whitespacesAndNewlines)`. */
function trimmed(text: string): string {
  return text.trim()
}

function paletteResults(query: string, mode: PaletteMode, found: FoundInFiles | null): PaletteRow[] {
  const needle = trimmed(query)
  const rows: Record<PaletteSection, PaletteRow[]> = {
    chats: chatRows(needle),
    actions: actionRows(needle, mode),
    files: found ? fileRows(found) : [],
    code: found ? codeRows(found) : [],
  }
  return SECTION_ORDER[mode].flatMap((section) => rows[section])
}

/** The last component of a repository path. */
function fileName(path: string): string {
  const slash = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'))
  return slash < 0 ? path : path.slice(slash + 1)
}

/** The folder of a repository path; null for a file at the root. */
function parentDirectory(path: string): string | null {
  const slash = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'))
  return slash <= 0 ? null : path.slice(0, slash)
}

/** Files: the project's files whose name matches, best first (`files/search`). */
function fileRows(found: FoundInFiles): PaletteRow[] {
  return found.files.map(
    (path): PaletteRow => ({
      id: `file-${path}`,
      section: 'files',
      title: fileName(path),
      snippet: null,
      trailing: null,
      subtitle: null,
      directory: parentDirectory(path),
      icon: 'file',
      kind: { kind: 'file', projectId: found.projectId, path },
    }),
  )
}

/** Code: the lines that contain the query, in path order (`files/grep`): "net.rs:41" over the line. */
function codeRows(found: FoundInFiles): PaletteRow[] {
  return found.matches.map(
    (match): PaletteRow => ({
      id: `code-${fileMatchId(match)}`,
      section: 'code',
      title: `${fileName(match.path)}:${match.line}`,
      snippet: match.text,
      trailing: null,
      subtitle: null,
      directory: parentDirectory(match.path),
      highlight: { start: match.highlight_start, end: match.highlight_end },
      icon: 'editor',
      kind: { kind: 'match', projectId: found.projectId, match },
    }),
  )
}

interface ScoredRow {
  row: PaletteRow
  score: number
  date: number
}

/// Chats: with no query, the selected project's eight most recent; with
/// one, up to twelve chats of every open project whose title or task text
/// matches (task matches rank slightly below title matches).
function chatRows(query: string): PaletteRow[] {
  const state = useApp.getState()
  const multipleProjects = state.projects.length > 1
  const scored: ScoredRow[] = []
  for (const project of state.projects) {
    const tasksBySession = new Map<string, TaskSummary[]>()
    for (const task of project.tasks) {
      const key = task.session_id ?? ''
      const list = tasksBySession.get(key)
      if (list) list.push(task)
      else tasksBySession.set(key, [task])
    }
    for (const session of project.sessions) {
      const tasks = tasksBySession.get(session.id) ?? []
      const subtitle = multipleProjects ? project.name : null
      const updated = sessionUpdatedDate(session)
      const base = {
        id: `chat-${project.id}-${session.id}`,
        section: 'chats' as const,
        title: session.title,
        trailing: TranscriptFormat.relative(updated),
        subtitle,
        icon: 'chat' as const,
        kind: { kind: 'chat' as const, projectId: project.id, sessionId: session.id },
      }
      if (query.length === 0) {
        if (project.id !== state.selectedProjectId) continue
        const first = tasks[0]
        const snippet = first ? (first.summary ?? first.objective) : null
        scored.push({ row: { ...base, snippet: snippet !== null ? ChatState.clip(snippet, 90) : null }, score: 0, date: updated.getTime() })
        continue
      }
      let best = ModelCatalog.fuzzyMatch(query, session.title)?.score ?? -1
      let snippet: string | null = null
      for (const task of tasks) {
        for (const text of [task.objective, task.summary ?? '']) {
          if (text.length === 0) continue
          const match = ModelCatalog.fuzzyMatch(query, text)
          if (!match) continue
          // Task text matches rank slightly below title matches.
          const score = match.score - 50
          if (score > best || (snippet === null && best < 0)) {
            best = Math.max(best, score)
            snippet = snippetAround(text, query)
          }
        }
      }
      if (best < 0) continue
      const first = tasks[0]
      if (snippet === null && first) snippet = ChatState.clip(first.summary ?? first.objective, 90)
      scored.push({ row: { ...base, snippet }, score: best, date: updated.getTime() })
    }
  }
  if (query.length === 0) {
    return scored
      .sort((a, b) => b.date - a.date)
      .slice(0, 8)
      .map((entry) => entry.row)
  }
  return scored
    .sort((a, b) => (a.score !== b.score ? b.score - a.score : b.date - a.date))
    .slice(0, 12)
    .map((entry) => entry.row)
}

/// Actions available now (some need a selected project or chat), then the
/// recent projects and Clear recent projects; fuzzy-matched on title and
/// detail. "Find in files…" is left out of the palette that already is it.
function actionRows(query: string, mode: PaletteMode): PaletteRow[] {
  const state = useApp.getState()
  const hasProject = state.projects.some((project) => project.id === state.selectedProjectId)
  const hasChat = selectedChat(state) !== null
  const updates = useUpdater.getState().status?.available === true
  const autoSave = getPref('editorAutoSave')
  const rows = PALETTE_ACTIONS.filter((action) => {
    const info = ACTION_INFO[action]
    if (action === 'findInFiles' && mode === 'files') return false
    return (!info.needsProject || hasProject) && (!info.needsChat || hasChat) && (!info.needsUpdater || updates)
  }).map((action): PaletteRow => {
    const info = ACTION_INFO[action]
    return {
      id: `action-${action}`,
      section: 'actions',
      title: info.title,
      snippet: info.detail,
      trailing: info.shortcut,
      macTrailing: info.macShortcut,
      trailingText: action === 'toggleAutoSave' ? (autoSave ? 'On' : 'Off') : null,
      subtitle: null,
      icon: info.icon,
      kind: { kind: 'action', action },
    }
  })
  const recents = sortedRecentProjects(getPref('recents'))
  const recentRows = recents.map((recent): PaletteRow => {
    const where = recent.hostId === null ? abbreviatedPath(recent.path) : `${recent.path} on ${recent.hostName ?? 'a remote host'}`
    return {
      id: `recent-${recentProjectId(recent)}`,
      section: 'actions',
      title: `Open ${recent.name}`,
      snippet: recent.pinned ? `${where} · pinned` : where,
      trailing: null,
      subtitle: null,
      icon: recent.hostId === null ? 'folder' : 'remoteHost',
      kind: { kind: 'recent', recent },
    }
  })
  const clearRow: PaletteRow[] = recents.some((recent) => !recent.pinned)
    ? [{ id: 'action-clearRecents', section: 'actions', title: 'Clear recent projects', snippet: 'Forget every recent project that is not pinned', trailing: null, subtitle: null, icon: 'trash', kind: { kind: 'clearRecents' } }]
    : []
  if (query.length === 0) return [...rows, ...recentRows.slice(0, RECENTS_SHOWN), ...clearRow]
  const matched: { row: PaletteRow; score: number }[] = []
  for (const row of [...rows, ...recentRows, ...clearRow]) {
    const match = ModelCatalog.fuzzyMatch(query, `${row.title} ${row.snippet ?? ''}`)
    if (match) matched.push({ row, score: match.score })
  }
  return matched.sort((a, b) => b.score - a.score).map((entry) => entry.row)
}

/** Case- and diacritic-folded form of one character. */
function fold(char: string): string {
  return char.normalize('NFD').replace(/\p{M}/gu, '').toLocaleLowerCase()
}

/// `CommandPalette.snippet(_:around:)`: a ~90 character window of `text`
/// around the first (case- and diacritic-insensitive) occurrence of `query`,
/// with 30 characters of lead and an ellipsis when it starts mid-text.
function snippetAround(text: string, query: string): string {
  const collapsed = ChatState.clip(text, 400)
  const chars = Array.from(collapsed)
  // The folded text, and for each of its UTF-16 offsets the character it came from.
  let folded = ''
  const owner: number[] = []
  chars.forEach((char, index) => {
    const piece = fold(char)
    folded += piece
    for (let i = 0; i < piece.length; i += 1) owner.push(index)
  })
  const foldedQuery = Array.from(query).map(fold).join('')
  const at = foldedQuery.length === 0 ? -1 : folded.indexOf(foldedQuery)
  if (at < 0) return ChatState.clip(collapsed, 90)
  const lower = owner[at] ?? 0
  const lead = 30
  const start = Math.max(0, lower - lead)
  let window = chars.slice(start).join('')
  if (start > 0) window = '…' + window
  return ChatState.clip(window, 90)
}
