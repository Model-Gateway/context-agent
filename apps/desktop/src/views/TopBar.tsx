import { useCallback, useLayoutEffect, useMemo, useRef, useState, type ReactNode } from 'react'
import { useReducedMotion } from '../components/BrailleSpinner'
import { Chip } from '../components/Chip'
import { IconButton } from '../components/IconButton'
import { formatShortcut, isMac } from '../components/platform'
import { Segmented, type SegmentedOption } from '../components/Segmented'
import { Tooltip } from '../components/Tooltip'
import { useApp, type AppStore, type SidebarItem } from '../state/app'
import { ChatState } from '../state/chat'
import { useUnsavedCount } from '../state/editor'
import { pendingApprovals, selectedProject, useIsEditorMode, type PendingApproval } from '../state/selectors'
import { Icon, type IconName } from '../theme/icons'
import { WindowControls } from './WindowControls'
import styles from './TopBar.module.css'

// MARK: - Layouts

/** One arrangement of the bar, from roomiest to tightest (`TopBar.Layout`). */
interface BarLayout {
  /** Width of the search field; null shows the magnifier button only. */
  paletteWidth: number | null
  /** The Agent | Editor switch without its titles. */
  compactSwitch: boolean
  /** The approvals pill without the chat's title. */
  compactPill: boolean
}

const ROOMIEST: BarLayout = { paletteWidth: 320, compactSwitch: false, compactPill: false }

/// `TopBar.layouts`: the search field narrows, then the approvals pill and
/// the switch lose their text (only near the minimum width with an approval
/// waiting); the field itself turns into an icon last.
const LAYOUTS: readonly BarLayout[] = [
  ROOMIEST,
  { paletteWidth: 220, compactSwitch: false, compactPill: false },
  { paletteWidth: 220, compactSwitch: false, compactPill: true },
  { paletteWidth: 140, compactSwitch: false, compactPill: true },
  { paletteWidth: 140, compactSwitch: true, compactPill: true },
  { paletteWidth: null, compactSwitch: true, compactPill: true },
]

/** `CenteredBarLayout(spacing:)`. */
const SPACING = 16
/** Room for the macOS traffic lights over the bar's leading edge (`TopBar.trafficLightsInset`). */
const TRAFFIC_LIGHTS_INSET = 92
/** The bar's padding before the first control where there are no traffic lights (Windows, Linux). */
const PLAIN_LEADING_INSET = 12
const LEADING_INSET = isMac ? TRAFFIC_LIGHTS_INSET : PLAIN_LEADING_INSET
const TRAILING_INSET = 14
/** The magnifier button that replaces the field last (`IconButton` at 16 pt). */
const PALETTE_ICON_WIDTH = 28

/** The two ends of the bar, each at full and at compact width. */
const PARTS = ['leading', 'leadingCompact', 'trailing', 'trailingCompact'] as const
type Part = (typeof PARTS)[number]
type Measured = Record<Part, number>

/** The widths the layout has to place the search field between. */
function endWidths(layout: BarLayout, measured: Measured): { leading: number; trailing: number } {
  return {
    leading: layout.compactSwitch ? measured.leadingCompact : measured.leading,
    trailing: layout.compactPill ? measured.trailingCompact : measured.trailing,
  }
}

// MARK: - TopBar

/**
 * `TopBar` (Views/Detail/DetailView.swift): the 52 px bar across the whole
 * window, above every pane: after the traffic lights (macOS) the
 * Agent | Editor switch and, in Agent mode, the Chat · Changes · Project
 * tabs; the palette's search field centred in the window, sliding aside only
 * when a neighbour would overlap (`CenteredBarLayout`); at the right the
 * approvals pill, the right-pane button and the Settings gear, then the
 * window controls on Windows and Linux. When space runs out it steps through
 * `LAYOUTS` like SwiftUI's `ViewThatFits`. Empty space drags the window and
 * a double-click maximises it (`data-tauri-drag-region`).
 */
export function TopBar() {
  const barRef = useRef<HTMLElement>(null)
  const contentRef = useRef<HTMLDivElement>(null)
  const measureRefs = useRef<Partial<Record<Part, HTMLElement | null>>>({})
  const [measured, setMeasured] = useState<Measured | null>(null)
  const [geometry, setGeometry] = useState<{ width: number; center: number } | null>(null)

  const measure = useCallback(() => {
    const width = (part: Part) => measureRefs.current[part]?.getBoundingClientRect().width ?? 0
    const next: Measured = { leading: width('leading'), leadingCompact: width('leadingCompact'), trailing: width('trailing'), trailingCompact: width('trailingCompact') }
    setMeasured((previous) => (previous && PARTS.every((part) => previous[part] === next[part]) ? previous : next))
    const bar = barRef.current
    const content = contentRef.current
    if (bar && content) {
      const available = content.clientWidth - LEADING_INSET - TRAILING_INSET
      // The window's centre, from the end of the leading inset.
      const center = bar.clientWidth / 2 - content.offsetLeft - LEADING_INSET
      setGeometry((previous) => (previous && previous.width === available && previous.center === center ? previous : { width: available, center }))
    }
  }, [])

  useLayoutEffect(() => {
    measure()
    const observer = new ResizeObserver(() => measure())
    for (const element of Object.values(measureRefs.current)) if (element) observer.observe(element)
    if (barRef.current) observer.observe(barRef.current)
    if (contentRef.current) observer.observe(contentRef.current)
    return () => observer.disconnect()
  }, [measure])

  // The widest arrangement that fits (`ViewThatFits(in: .horizontal)`), and
  // where its search field goes (`CenteredBarLayout.placeSubviews`): centred
  // in the window, slid aside only as far as needed to keep `SPACING` from
  // both ends.
  let layout = ROOMIEST
  let paletteLeft: number | null = null
  if (measured && geometry) {
    const fits = (candidate: BarLayout) => {
      const { leading, trailing } = endWidths(candidate, measured)
      return leading + (candidate.paletteWidth ?? PALETTE_ICON_WIDTH) + trailing + SPACING * 2 <= geometry.width
    }
    layout = LAYOUTS.find(fits) ?? LAYOUTS[LAYOUTS.length - 1] ?? ROOMIEST
    const { leading, trailing } = endWidths(layout, measured)
    const palette = layout.paletteWidth ?? PALETTE_ICON_WIDTH
    const lowest = leading + SPACING
    const highest = geometry.width - trailing - SPACING - palette
    paletteLeft = LEADING_INSET + Math.max(lowest, Math.min(geometry.center - palette / 2, highest))
  }

  const slot = (part: Part, content: ReactNode) => (
    <div
      ref={(element) => {
        measureRefs.current[part] = element
      }}
      className={styles.measureSlot}
    >
      {content}
    </div>
  )

  return (
    <header ref={barRef} className={styles.bar} aria-label="Top bar" data-tauri-drag-region>
      <div ref={contentRef} className={styles.content} style={{ paddingLeft: LEADING_INSET, paddingRight: TRAILING_INSET }} data-tauri-drag-region>
        <Leading compact={layout.compactSwitch} />
        <div className={styles.dragFill} data-tauri-drag-region />
        <Trailing compact={layout.compactPill} />
        <div className={styles.palette} style={{ left: paletteLeft ?? undefined, visibility: paletteLeft === null ? 'hidden' : undefined }}>
          {layout.paletteWidth !== null ? <PaletteField width={layout.paletteWidth} /> : <PaletteIconButton />}
        </div>
        {/* What `ViewThatFits` measures: both ends at their ideal widths. */}
        <div className={styles.measure} aria-hidden="true" inert>
          {slot('leading', <Leading compact={false} />)}
          {slot('leadingCompact', <Leading compact />)}
          {slot('trailing', <Trailing compact={false} />)}
          {slot('trailingCompact', <Trailing compact />)}
        </div>
      </div>
      {isMac ? null : <WindowControls />}
    </header>
  )
}

// MARK: - Search field

function openPalette(): void {
  useApp.getState().showPalette('all')
}

const PALETTE_HELP = 'Search chats, files and actions'
const PALETTE_LABEL = 'Search chats and files, opens the command palette'

/** Looks like a search field; clicking it opens the command palette. */
function PaletteField({ width }: { width: number }) {
  return (
    <Tooltip content={PALETTE_HELP} shortcut="mod+K">
      <button type="button" className={styles.paletteField} style={{ width }} aria-label={PALETTE_LABEL} onClick={openPalette}>
        <Icon name="search" size={11.5} className={styles.paletteIcon} />
        <span className={styles.paletteText}>Search</span>
        <span className={styles.paletteHint} aria-hidden="true">
          {formatShortcut('mod+K')}
        </span>
      </button>
    </Tooltip>
  )
}

function PaletteIconButton() {
  return (
    <Tooltip content={PALETTE_HELP} shortcut="mod+K">
      <IconButton icon="search" label={PALETTE_LABEL} noTooltip onClick={openPalette} />
    </Tooltip>
  )
}

// MARK: - Leading group

/** The Agent | Editor switch and, in Agent mode, the page tabs. */
function Leading({ compact }: { compact: boolean }) {
  const editing = useIsEditorMode()
  return (
    <div className={styles.leading}>
      <ModeSwitch compact={compact} />
      {editing ? null : (
        <>
          <span className={styles.separator} aria-hidden="true" />
          <TabSwitcher />
        </>
      )}
    </div>
  )
}

/// `ModeSwitch`: Agent | Editor, a grey track with the current mode's card
/// on it. The editor needs a project; its half shows a dot while files have
/// unsaved edits and it is not on show.
function ModeSwitch({ compact }: { compact: boolean }) {
  const editing = useIsEditorMode()
  const project = useApp(selectedProject)
  const unsaved = useUnsavedCount(project)
  const reduced = useReducedMotion()
  const trackRef = useRef<HTMLDivElement>(null)
  /** Where the card lies: over the selected half (`matchedGeometryEffect`). */
  const [card, setCard] = useState<{ left: number; width: number } | null>(null)

  useLayoutEffect(() => {
    const track = trackRef.current
    if (!track) return
    const place = () => {
      const half = track.querySelector<HTMLElement>('[aria-pressed="true"]')
      if (!half) return
      const next = { left: half.offsetLeft, width: half.offsetWidth }
      setCard((previous) => (previous && previous.left === next.left && previous.width === next.width ? previous : next))
    }
    place()
    const observer = new ResizeObserver(place)
    observer.observe(track)
    return () => observer.disconnect()
  }, [editing, compact])

  const setEditorMode = (value: boolean) => useApp.getState().setEditorMode(value)
  return (
    <div ref={trackRef} className={styles.modeSwitch} role="group" aria-label="Mode">
      {card ? <span className={[styles.modeCard, reduced ? '' : styles.modeCardMoving].filter(Boolean).join(' ')} style={{ width: card.width, transform: `translateX(${card.left}px)` }} aria-hidden="true" /> : null}
      <ModeHalf title="Agent" icon="chat" selected={!editing} compact={compact} help="Chat with the agent" shortcut="mod+1" onSelect={() => setEditorMode(false)} />
      <ModeHalf
        title="Editor"
        icon="editor"
        selected={editing}
        compact={compact}
        dot={!editing && unsaved > 0}
        disabled={project === null}
        help={unsaved > 0 ? `Edit files beside the chat (${formatShortcut('mod+4')}) · ${unsaved} unsaved` : 'Edit files beside the chat'}
        shortcut={unsaved > 0 ? undefined : 'mod+4'}
        onSelect={() => setEditorMode(true)}
      />
    </div>
  )
}

interface ModeHalfProps {
  title: string
  icon: IconName
  selected: boolean
  compact: boolean
  dot?: boolean
  disabled?: boolean
  help: string
  shortcut?: string
  onSelect: () => void
}

function ModeHalf({ title, icon, selected, compact, dot = false, disabled = false, help, shortcut, onSelect }: ModeHalfProps) {
  return (
    <Tooltip content={help} shortcut={shortcut}>
      <button
        type="button"
        className={[styles.modeHalf, selected ? styles.modeSelected : '', compact ? styles.modeCompact : ''].filter(Boolean).join(' ')}
        aria-label={title}
        aria-pressed={selected}
        disabled={disabled}
        onClick={onSelect}
      >
        <span className={styles.modeIcon}>
          <Icon name={icon} size={11.5} />
        </span>
        {compact ? null : <span>{title}</span>}
        {dot ? <span className={styles.modeDot} aria-hidden="true" /> : null}
      </button>
    </Tooltip>
  )
}

const TABS: readonly { item: SidebarItem; title: string; shortcut: string }[] = [
  { item: 'chat', title: 'Chat', shortcut: 'mod+1' },
  { item: 'changes', title: 'Changes', shortcut: 'mod+2' },
  { item: 'project', title: 'Project', shortcut: 'mod+3' },
]

/// `TabSwitcher`: Chat · Changes · Project, the screens of Agent mode; the
/// one on show has a grey fill. Disabled without a project.
function TabSwitcher() {
  const sidebarItem = useApp((state) => state.sidebarItem)
  const hasProject = useApp((state) => selectedProject(state) !== null)
  const dirty = useApp((state) => selectedProject(state)?.dirtyCount ?? 0)
  const options: SegmentedOption<SidebarItem>[] = TABS.map((tab) => ({
    value: tab.item,
    label: tab.title,
    shortcut: tab.shortcut,
    badge: tab.item === 'changes' ? dirty : 0,
  }))
  return (
    <Segmented<SidebarItem>
      options={options}
      // No tab is on show without a project (Welcome and the like match none anyway).
      value={hasProject ? sidebarItem : 'welcome'}
      disabled={!hasProject}
      aria-label="Tabs"
      onChange={(item) => {
        const state = useApp.getState()
        state.setSidebarItem(item)
        if (item === 'chat') state.focusComposer()
      }}
    />
  )
}

// MARK: - Trailing group

/** What the approvals pill draws, as one string (the store's objects change in place). */
function approvalsSignature(state: AppStore): string {
  const approvals = pendingApprovals(state)
  const first = approvals[0]
  if (!first) return ''
  return `${approvals.length}|${first.request.id}|${first.request.summary}|${first.chat.projectId}|${first.chat.sessionId}|${first.chat.title}`
}

/** The right end: the approvals pill, the right-pane button and the Settings gear. */
function Trailing({ compact }: { compact: boolean }) {
  const approvalsKey = useApp(approvalsSignature)
  const approvals = useMemo(() => (approvalsKey === '' ? [] : pendingApprovals(useApp.getState())), [approvalsKey])
  const editing = useIsEditorMode()
  const paneVisible = useApp((state) => (editing ? state.editorChatVisible : state.inspectorVisible))
  const onSettings = useApp((state) => state.sidebarItem === 'account')
  const first = approvals[0]
  return (
    <div className={styles.trailing} data-tauri-drag-region>
      {first ? <ApprovalsPill count={approvals.length} first={first} compact={compact} /> : null}
      <Tooltip content={editing ? 'The agent chat beside your files' : 'Model, context, files, terminal, agents and browser'} shortcut="mod+shift+I">
        <IconButton
          icon="inspector"
          label={`${paneVisible ? 'Hide' : 'Show'} ${editing ? 'chat' : 'inspector'}`}
          isActive={paneVisible}
          noTooltip
          onClick={() => useApp.getState().toggleRightPane()}
        />
      </Tooltip>
      <IconButton icon="settings" label="Settings" shortcut="mod+," isActive={onSettings} onClick={() => useApp.getState().openSettings()} />
    </div>
  )
}

/// "1 approval waiting · “<chat>”" in `warning`: a click selects that
/// project and chat.
function ApprovalsPill({ count, first, compact }: { count: number; first: PendingApproval; compact: boolean }) {
  const title = count === 1 ? '1 approval waiting' : `${count} approvals waiting`
  const chat = first.chat
  const open = () => {
    const state = useApp.getState()
    state.selectProject(chat.projectId, false)
    void state.selectSession(chat.sessionId)
  }
  return (
    <Tooltip content={`${first.request.summary} — click to open the chat`}>
      <Chip variant="tinted" tint="var(--warning)" icon="approval" aria-label={`${title} in ${chat.title}; open the chat`} onClick={open}>
        {compact ? title : `${title} · “${ChatState.clip(chat.title, 28)}”`}
      </Chip>
    </Tooltip>
  )
}
