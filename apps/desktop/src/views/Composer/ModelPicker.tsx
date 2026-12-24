// Port of apps/macos/ContextAgent/Views/Composer/ModelPicker.swift and
// ModelPickerPanel.swift (apps/macos/ARCHITECTURE.md "Model picker").

import { memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent, type RefObject } from 'react'
import { createPortal } from 'react-dom'
import { errorText } from '../../backend/errors'
import { modelStatSavingsLabel, type CapabilitySummary } from '../../backend/types'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { ContextMenu } from '../../components/ContextMenu'
import { MiddleTruncate, type TextRun } from '../../components/MiddleTruncate'
import { ModelLogo } from '../../components/ModelLogo'
import { useOverlay } from '../../components/overlays'
import { toasts } from '../../components/toasts'
import { Tooltip } from '../../components/Tooltip'
import { matchSegments, type ModelMatch, type ModelSection } from '../../models/modelCatalog'
import { useModelsDevVersion } from '../../models/modelsDev'
import { usePref } from '../../models/preferences'
import { useApp, useProjectValue } from '../../state/app'
import type { ProjectState } from '../../state/project'
import { Icon, type IconName } from '../../theme/icons'
import type { EffortSelection } from './effortSelection'
import { EffortSection } from './EffortSlider'
import styles from './ModelPicker.module.css'

// MARK: - Panel

const WIDTH = 280
const GAP = 8
const MARGIN = 6
const MAX_HEIGHT = 460
/** The card without a status line; what "has room" is measured against. */
const USUAL_HEIGHT = 363

export interface ModelPickerProps {
  /** `modelPickerVisible`. */
  open: boolean
  onClose: () => void
  /** The composer's card: the picker lines up with its right edge. */
  cardRef: RefObject<HTMLElement | null>
  /** From the card's bottom edge up to the chip's top one, in px. */
  chipTop: number
  project: ProjectState
  effort: EffortSelection
}

/// `ModelPickerPanel`: the picker under the composer's card, or over the
/// model chip and growing upwards where there is no room below.
export function ModelPicker({ open, ...props }: ModelPickerProps) {
  return open ? <Panel {...props} /> : null
}

function Panel({ onClose, cardRef, chipTop, project, effort }: Omit<ModelPickerProps, 'open'>) {
  const panelRef = useRef<HTMLDivElement>(null)
  const searchRef = useRef<HTMLInputElement>(null)
  const [place, setPlace] = useState<CSSProperties | null>(null)
  const placed = place !== null

  // A click elsewhere only closes the picker, as with the app's menus.
  useOverlay({ open: placed, ref: panelRef, onDismiss: onClose, menu: true })

  useLayoutEffect(() => {
    const card = cardRef.current?.getBoundingClientRect()
    if (!card || card.width === 0) return
    const under = window.innerHeight - MARGIN - (card.bottom + GAP)
    const over = card.bottom - chipTop - GAP - MARGIN
    const isAbove = under < USUAL_HEIGHT && (over >= USUAL_HEIGHT || over > under)
    setPlace({
      left: Math.max(MARGIN, Math.min(card.right, window.innerWidth - MARGIN) - WIDTH),
      maxHeight: Math.min(isAbove ? over : under, MAX_HEIGHT),
      ...(isAbove ? { bottom: window.innerHeight - (card.bottom - chipTop - GAP) } : { top: card.bottom + GAP }),
    })
  }, [cardRef, chipTop])

  useLayoutEffect(() => {
    if (placed) searchRef.current?.focus({ preventScroll: true })
  }, [placed])

  const closeRef = useRef(onClose)
  useLayoutEffect(() => {
    closeRef.current = onClose
  })
  useEffect(() => {
    const close = () => closeRef.current()
    // What lies under the picker stays where it is.
    const onWheel = (event: WheelEvent) => {
      if (!(event.target instanceof Node && panelRef.current?.contains(event.target))) event.preventDefault()
    }
    window.addEventListener('resize', close)
    window.addEventListener('blur', close)
    window.addEventListener('wheel', onWheel, { capture: true, passive: false })
    return () => {
      window.removeEventListener('resize', close)
      window.removeEventListener('blur', close)
      window.removeEventListener('wheel', onWheel, true)
    }
  }, [])

  // The composer went away under it, with its chat or its tab.
  const mounted = useRef(false)
  useEffect(() => {
    mounted.current = true
    const card = cardRef.current
    const observer = new ResizeObserver(() => {
      if (card && card.getClientRects().length === 0) closeRef.current()
    })
    if (card) observer.observe(card)
    return () => {
      observer.disconnect()
      mounted.current = false
      window.setTimeout(() => {
        if (!mounted.current) closeRef.current()
      }, 0)
    }
  }, [cardRef])

  return createPortal(
    <div
      ref={panelRef}
      role="dialog"
      aria-label="Model and effort"
      className={styles.panel}
      style={place ?? { visibility: 'hidden' }}
      // A portal's events also reach the composer it was opened from.
      onMouseDown={(event) => event.stopPropagation()}
      onPointerDown={(event) => event.stopPropagation()}
      onClick={(event) => event.stopPropagation()}
      onPaste={(event) => event.stopPropagation()}
    >
      <PickerContent project={project} effort={effort} searchRef={searchRef} />
    </div>,
    document.body,
  )
}

// MARK: - Rows

/** The recent models listed; older ones are under All models again. */
const RECENT_LIMIT = 3
const ROW_HEIGHT = 30
const HEADER_HEIGHT = 26

type Row =
  | { id: string; kind: 'header'; title: string }
  | { id: string; kind: 'model'; match: ModelMatch; recent: boolean; runs: TextRun[] }
  | { id: string; kind: 'custom'; typed: string; runs: TextRun[] }

/** `rows(query:)`. */
function buildRows(project: ProjectState, query: string): Row[] {
  const catalog = project.models
  const app = useApp.getState()
  const out: Row[] = []
  let recent = new Set<string>()
  const sections = catalog.sections(query, (id) => app.modelDisplayName(id))
  for (const section of sections) {
    let items = section.items
    if (section.kind === 'recent') {
      items = items.slice(0, RECENT_LIMIT)
      recent = new Set(items.map((item) => item.name))
    } else {
      items = items.filter((item) => !recent.has(item.name))
    }
    if (items.length === 0) continue
    out.push({ id: `header:${section.id}`, kind: 'header', title: section.kind === 'all' && query === '' ? 'All models' : groupTitle(section, sections) })
    for (const item of items) {
      out.push({ id: `${section.id}:${item.name}`, kind: 'model', match: item, recent: section.kind === 'recent', runs: highlighted(item) })
    }
  }
  if (catalog.offersCustomName(query)) {
    const typed = query.trim()
    out.push({ id: 'custom', kind: 'custom', typed, runs: [{ text: `Use “${typed}” as the model name` }] })
  }
  return out
}

/// The maker's name over its models ("Anthropic"), unless two groups would
/// have the same; then the prefix the group was made by.
function groupTitle(section: ModelSection, sections: readonly ModelSection[]): string {
  const app = useApp.getState()
  const maker = (of: ModelSection): string | null => {
    if (of.kind !== 'group') return null
    const names = new Set(of.items.flatMap((item) => app.modelInfo(item.name)?.labName ?? []))
    return names.size === 1 ? ([...names][0] ?? null) : null
  }
  const name = maker(section)
  if (name !== null && sections.filter((other) => maker(other) === name).length === 1) return name
  return section.title.slice(0, 1).toUpperCase() + section.title.slice(1)
}

/** `highlighted(_:)`: matched runs in `accent` semibold. */
function highlighted(match: ModelMatch): TextRun[] {
  return matchSegments(match).map((segment) => ({ text: segment.text, className: segment.matched ? styles.matched : undefined }))
}

/** `capabilityLine(_:)`: the probe's blocking issue for a model that cannot run agent tasks. */
function capabilityLine(capability: CapabilitySummary): string {
  const issue = capability.issues[0]
  return 'Not usable for agent runs' + (issue !== undefined ? `: ${issue}` : '')
}

/// Closes the picker and runs `models/switch` in the background: the
/// composer chip shows "Switching…", and a failure or a model the probe
/// rules out for agent runs comes back as a toast. Choosing the current
/// model again re-runs the switch unless it last passed the probe, so a
/// model that failed validation gets probed again. Allowed while a task
/// runs: that turn keeps its model, the next one uses the new model.
function chooseModel(name: string, project: ProjectState): void {
  if (project.switchingModel !== null) return
  const app = useApp.getState()
  app.setModelPickerVisible(false)
  const last = project.models.lastSwitch
  const passed = last !== null && last.model === name && last.capability.agent_capable
  if (name === project.info.model && passed) return
  const display = app.modelDisplayName(name)
  void (async () => {
    try {
      const result = await app.switchModel(name)
      if (!result.capability.agent_capable) toasts.push({ message: `${display}: ${capabilityLine(result.capability)}`, level: 'warning' })
    } catch (error) {
      const message = errorText(error)
      toasts.push({ message: `Could not switch to ${display}: ${message}`, level: 'error', details: message })
    }
  })()
}

// MARK: - Content

interface PickerContentProps {
  project: ProjectState
  effort: EffortSelection
  searchRef: RefObject<HTMLInputElement | null>
}

/// `ModelPicker`: auto-focused search, a "Recent" section, prefix groups past
/// 12 entries, fuzzy matches with highlighted runs, a trailing "Use “<typed>”
/// as the model name" row, loading / list-error / switching / capability
/// states, and the effort slider under the list. ↑↓ and Return choose a model
/// from the search field, Tab goes to the slider and back.
function PickerContent({ project, effort, searchRef }: PickerContentProps) {
  const [query, setQuery] = useState('')
  /** Index into the selectable rows (headers are skipped). */
  const [selected, setSelected] = useState(0)
  /// Bumped by ↑↓ and typing; only these scroll the selection into view
  /// (hover selects without scrolling, so the list never moves under the cursor).
  const [scrollRequest, setScrollRequest] = useState(0)
  /// Screen location of the last hover that changed the selection. A hover
  /// at the same location comes from rows scrolling under a still cursor
  /// and is ignored, so arrow keys keep their selection.
  const lastHover = useRef<{ x: number; y: number } | null>(null)
  const listRef = useRef<HTMLDivElement>(null)
  const sliderRef = useRef<HTMLDivElement>(null)

  // What the rows are built from; each changes identity when it changes.
  const currentModel = useProjectValue(project, (p) => p.info.model, '')
  const switching = useProjectValue(project, (p) => p.switchingModel !== null, false)
  const models = useProjectValue(project, (p) => p.models.models, project.models.models)
  const loading = useProjectValue(project, (p) => p.models.loading, false)
  const listError = useProjectValue(project, (p) => p.models.error, null)
  const switchError = useProjectValue(project, (p) => p.models.switchError, null)
  const lastSwitch = useProjectValue(project, (p) => p.models.lastSwitch, null)
  const current = useProjectValue(project, (p) => p.models.current, null)
  useProjectValue(project, (p) => p.models.stats, null)
  const recents = usePref('modelRecents')
  const modelsDevVersion = useModelsDevVersion()
  const baseURL = useApp((state) => state.config?.model.base_url ?? '')

  // The catalogue is mutated in place; these are its change signals.
  const signals = [project, models, current, listError, recents, modelsDevVersion, baseURL]
  const rows = useMemo(() => buildRows(project, query), [query, ...signals])
  /// Fits the whole list, up to about seven rows. Taken without the query,
  /// so that nothing moves while typing.
  const listHeight = useMemo(() => {
    const content = buildRows(project, '').reduce((height, row) => height + (row.kind === 'header' ? HEADER_HEIGHT : ROW_HEIGHT) + 1, 8)
    return Math.min(Math.max(content, 100), 213)
  }, signals)
  const choices = useMemo(() => rows.filter((row) => row.kind !== 'header'), [rows])
  const selectedRow = choices[Math.min(Math.max(selected, 0), choices.length - 1)] ?? null
  const selectedId = selectedRow?.id ?? null

  // Normally prefetched when the project opened; fetches only when missing or stale.
  useEffect(() => {
    void useApp.getState().refreshModels(false)
  }, [])

  // Only as far as needed to show the row.
  useLayoutEffect(() => {
    if (scrollRequest > 0) listRef.current?.querySelector('[aria-selected="true"]')?.scrollIntoView({ block: 'nearest' })
  }, [scrollRequest])

  const changeQuery = (value: string) => {
    setQuery(value)
    setSelected(0)
    setScrollRequest((n) => n + 1)
  }

  const move = (delta: number) => {
    if (choices.length === 0) return
    setSelected((index) => Math.min(Math.max(index + delta, 0), choices.length - 1))
    setScrollRequest((n) => n + 1)
  }

  // The slider keeps its own keys.
  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.nativeEvent.isComposing || event.keyCode === 229) return
    switch (event.key) {
      case 'ArrowUp':
        move(-1)
        break
      case 'ArrowDown':
        move(1)
        break
      case 'Tab':
        ;(document.activeElement === sliderRef.current ? searchRef : sliderRef).current?.focus({ preventScroll: true })
        break
      case 'Enter':
        // Never the composer's, whatever has the focus here.
        event.stopPropagation()
        if (event.target !== searchRef.current || event.metaKey || event.ctrlKey || event.altKey) return
        if (selectedRow?.kind === 'model') chooseModel(selectedRow.match.name, project)
        else if (selectedRow?.kind === 'custom') chooseModel(selectedRow.typed, project)
        break
      default:
        return
    }
    event.preventDefault()
  }

  const choicesRef = useRef(choices)
  useLayoutEffect(() => {
    choicesRef.current = choices
  })
  const onRowHover = useCallback((rowId: string, event: PointerEvent<HTMLElement>) => {
    const last = lastHover.current
    if (last && last.x === event.screenX && last.y === event.screenY) return
    lastHover.current = { x: event.screenX, y: event.screenY }
    const index = choicesRef.current.findIndex((row) => row.id === rowId)
    if (index >= 0) setSelected(index)
  }, [])
  const onChoose = useCallback((name: string) => chooseModel(name, project), [project])
  const onRemoveRecent = useCallback((name: string) => project.models.removeRecent(name), [project])

  const app = useApp.getState()
  const ruledOut = lastSwitch !== null && lastSwitch.model === currentModel && !lastSwitch.capability.agent_capable
  const showsLoading = loading && models.length === 0

  return (
    <div className={styles.picker} onKeyDown={onKeyDown}>
      <div className={styles.search}>
        <Icon name="search" size={11.5} className={styles.searchIcon} />
        <input
          ref={searchRef}
          className={styles.searchField}
          placeholder="Search models"
          aria-label="Search models"
          spellCheck={false}
          autoComplete="off"
          value={query}
          onChange={(event) => changeQuery(event.target.value)}
        />
        {query !== '' ? (
          <Tooltip content="Clear">
            <button type="button" tabIndex={-1} aria-label="Clear search" className={styles.clear} onMouseDown={(event) => event.preventDefault()} onClick={() => changeQuery('')}>
              <Icon name="clear" size={11.5} />
            </button>
          </Tooltip>
        ) : null}
      </div>
      <div ref={listRef} className={styles.list} style={{ height: listHeight }} role="listbox" aria-label="Models">
        {rows.map((row) => {
          if (row.kind === 'header') {
            return (
              <div key={row.id} className={styles.header} role="presentation">
                {row.title}
              </div>
            )
          }
          const name = row.kind === 'model' ? row.match.name : null
          const stat = name !== null ? app.modelStat(name, project) : null
          return (
            <ModelRow
              key={row.id}
              rowId={row.id}
              value={row.kind === 'model' ? row.match.name : row.typed}
              runs={row.runs}
              isCustom={row.kind === 'custom'}
              savings={stat ? modelStatSavingsLabel(stat) : null}
              isCurrent={name === currentModel}
              isSelected={row.id === selectedId}
              interactive={!switching}
              help={row.kind === 'model' && row.match.display !== row.match.name ? row.match.name : null}
              onRemoveRecent={row.kind === 'model' && row.recent ? onRemoveRecent : null}
              onChoose={onChoose}
              onHover={onRowHover}
            />
          )
        })}
        {rows.length === 0 ? <div className={styles.empty}>{showsLoading ? 'Loading models…' : 'No models listed'}</div> : null}
      </div>
      {/* Only with something to report. */}
      {switching || switchError !== null || showsLoading || listError !== null || ruledOut ? (
        <div className={styles.status} role="status">
          {switching ? <StatusSpinner text="Switching… probing the endpoint can take up to 2 min" /> : null}
          {switchError !== null ? <StatusLine icon="failed" text={switchError} /> : null}
          {showsLoading ? (
            <StatusSpinner text="Loading models…" />
          ) : listError !== null ? (
            <div className={styles.listError}>
              <StatusLine icon="warning" text={listError} />
              {loading ? (
                <span role="img" aria-label="Refreshing models">
                  <BrailleSpinner size={11} tint="var(--text-secondary)" />
                </span>
              ) : (
                <Tooltip content="Fetch the model list again">
                  <button type="button" tabIndex={-1} className={styles.refresh} onMouseDown={(event) => event.preventDefault()} onClick={() => void useApp.getState().refreshModels(true)}>
                    Refresh
                  </button>
                </Tooltip>
              )}
            </div>
          ) : null}
          {/* Capabilities are in the right sidebar; only a probe that rules the model out is worth a line here. */}
          {ruledOut && lastSwitch ? <StatusLine icon="failed" text={capabilityLine(lastSwitch.capability)} /> : null}
        </div>
      ) : null}
      <div className={styles.divider} aria-hidden="true" />
      <EffortSection selection={effort} offered={app.modelInfo(currentModel)?.effortLevels} sliderRef={sliderRef} />
    </div>
  )
}

function StatusSpinner({ text }: { text: string }) {
  return (
    <div className={styles.statusSpinner}>
      <BrailleSpinner size={11} tint="var(--text-secondary)" />
      <span>{text}</span>
    </div>
  )
}

function StatusLine({ icon, text }: { icon: IconName; text: string }) {
  return (
    <div className={styles.statusLine}>
      <Icon name={icon} size={10} className={styles.statusIcon} />
      <span className={styles.statusText}>{text}</span>
    </div>
  )
}

// MARK: - Row

interface ModelRowProps {
  rowId: string
  /** The model name (or typed custom name) choosing the row switches to. */
  value: string
  runs: TextRun[]
  isCustom: boolean
  /** What ModelGateway saves on this model ("−40%"). */
  savings: string | null
  isCurrent: boolean
  /** Under the pointer, or reached with the arrow keys. */
  isSelected: boolean
  interactive: boolean
  /** The model id when it differs from the shown name. */
  help: string | null
  onRemoveRecent: ((name: string) => void) | null
  onChoose: (value: string) => void
  onHover: (rowId: string, event: PointerEvent<HTMLElement>) => void
}

const ModelRow = memo(function ModelRow({ rowId, value, runs, isCustom, savings, isCurrent, isSelected, interactive, help, onRemoveRecent, onChoose, onHover }: ModelRowProps) {
  return (
    <ContextMenu items={() => [onRemoveRecent !== null && { label: 'Remove from recent', icon: 'close', onSelect: () => onRemoveRecent(value) }]}>
      <Tooltip content={help ?? ''} disabled={help === null}>
        <button
          type="button"
          role="option"
          aria-selected={isSelected}
          aria-current={isCurrent || undefined}
          tabIndex={-1}
          disabled={!interactive}
          className={[styles.row, isSelected ? styles.selected : '', isCurrent ? styles.current : ''].filter(Boolean).join(' ')}
          // The keyboard stays with the search field.
          onMouseDown={(event) => event.preventDefault()}
          onClick={() => onChoose(value)}
          onPointerEnter={(event) => onHover(rowId, event)}
        >
          {isCustom ? (
            <span className={styles.rowIcon}>
              <Icon name="addCustom" size={11.5} />
            </span>
          ) : (
            <ModelLogo modelId={value} size={15} tint={isCurrent ? 'var(--text-primary)' : 'var(--text-secondary)'} />
          )}
          <MiddleTruncate natural text={runs.map((run) => run.text).join('')} runs={runs} />
          <span className={styles.space} />
          {savings !== null ? <span className={styles.savings}>{savings}</span> : null}
          {isCurrent ? <Icon name="copied" size={11.5} className={styles.check} /> : null}
        </button>
      </Tooltip>
    </ContextMenu>
  )
})
