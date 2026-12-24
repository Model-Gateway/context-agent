import { memo, useCallback, useMemo, useRef, type KeyboardEvent, type MouseEvent, type ReactNode } from 'react'
import { gitFileHalfCode, gitFileInIndex, gitFileIsConflicted, gitStagedFiles, gitUnstagedFiles, type GitFileStatus, type GitLogEntry, type GitStatus } from '../../backend/types'
import { BareButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { CheckBox } from '../../components/CheckBox'
import { ContextMenu } from '../../components/ContextMenu'
import { IconButton } from '../../components/IconButton'
import { LineCounts, spokenLineCounts } from '../../components/LineCounts'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { prefersReducedMotion } from '../../components/overlays'
import { Tooltip } from '../../components/Tooltip'
import { changeCardFile, changeCardId, type ChangeCard } from '../../models/changeCard'
import { useApp, useProjectValue } from '../../state/app'
import { setIncluded } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { Icon } from '../../theme/icons'
import { fileMenuItems, type ChangesDialogs } from './changesDialogs'
import { changesStatusLabel, changesStatusTint, counted, directoryOf, lastPathComponent } from './changesStatus'
import { CommitBox } from './CommitBox'
import { NearContext, useIsNear, useNearObserver } from './measure'
import { MoreMenu } from './MoreMenu'
import styles from './ChangeListPane.module.css'

/** The heights of `.row` and the gap of `.rows` in the stylesheet: rows far from the screen are left out. */
const ROW_HEIGHT = 46
const ROW_GAP = 2
const ROWS_PER_CHUNK = 40

export interface ChangeListPaneProps {
  project: ProjectState
  status: GitStatus
  dialogs: ChangesDialogs
  /** In the editor's narrow left pane: files open in the editor, and the header leads to the full page. */
  isBesideEditor?: boolean
}

interface Row {
  file: GitFileStatus
  staged: boolean
}

/// `ChangeListPane`: header, "Ready to commit", "Not included", recent
/// commits, and the commit box at the bottom.
export function ChangeListPane({ project, status, dialogs, isBesideEditor = false }: ChangeListPaneProps) {
  const gitError = useProjectValue(project, (p) => p.gitError, null)
  const commitLog = useProjectValue<readonly GitLogEntry[]>(project, (p) => p.commitLog, [])
  const listRef = useRef<HTMLDivElement>(null)
  const watch = useNearObserver(listRef)

  const ready = useMemo(() => gitStagedFiles(status), [status])
  const left = useMemo(() => gitUnstagedFiles(status), [status])

  /** A deleted file, or a new folder listed as one entry, has only its page. */
  const open = useCallback(
    (file: GitFileStatus) => {
      const hasText = !file.status.startsWith('D') && !file.path.endsWith('/')
      useApp.getState().reveal(file.path, project, hasText ? 'openInEditor' : 'showInChanges')
    },
    [project],
  )
  const select = useCallback(
    ({ file, staged }: Row) => {
      useApp.getState().selectChange(file.path, project, staged)
      if (isBesideEditor) open(file)
    },
    [project, isBesideEditor, open],
  )
  const toggle = useCallback(
    ({ file, staged }: Row) => setIncluded(!(project.pendingInclude[changeCardId(file.path, staged)] ?? staged), [file], project, staged),
    [project],
  )

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (event.altKey || event.metaKey || event.ctrlKey || event.shiftKey) return
    const rows: Row[] = [...ready.map((file) => ({ file, staged: true })), ...left.map((file) => ({ file, staged: false }))]
    const current = rows.findIndex(({ file, staged }) => file.path === project.selectedChangePath && staged === project.selectedChangeStaged)
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      event.preventDefault()
      const next = current < 0 ? 0 : event.key === 'ArrowDown' ? current + 1 : current - 1
      const row = rows[next]
      if (!row) return
      if (listRef.current) revealRow(listRef.current, row.staged, row.staged ? next : next - ready.length)
      useApp.getState().selectChange(row.file.path, project, row.staged)
      return
    }
    // The buttons in the list have Space and Return for themselves.
    const row = rows[current]
    if (!row || event.target !== event.currentTarget) return
    if (event.key === ' ') {
      event.preventDefault()
      toggle(row)
    } else if (event.key === 'Enter' && isBesideEditor) {
      event.preventDefault()
      open(row.file)
    }
  }

  /** The list takes the focus, whatever in it was pressed: the arrow keys go on from there. */
  const onMouseDown = (event: MouseEvent<HTMLDivElement>) => {
    if (event.button !== 0 || event.target === event.currentTarget) return
    event.preventDefault()
    listRef.current?.focus({ preventScroll: true })
  }

  const group = { project, dialogs, onSelect: select, onToggle: toggle }
  return (
    <div className={[styles.pane, isBesideEditor ? styles.besideEditor : ''].filter(Boolean).join(' ')} role="group" aria-label="Changed files">
      <Header project={project} count={status.files.length} isBesideEditor={isBesideEditor} />
      {gitError !== null ? <ErrorBanner error={gitError} onRetry={() => void project.refreshGit()} /> : null}
      <div ref={listRef} className={styles.list} tabIndex={0} aria-label="Files" onKeyDown={onKeyDown} onMouseDown={onMouseDown}>
        <NearContext value={watch}>
          {ready.length > 0 ? (
            <Group {...group} files={ready} staged title={isBesideEditor ? 'Ready' : 'Ready to commit'}>
              <TextButton onClick={() => setIncluded(false, ready, project)}>Leave out all</TextButton>
            </Group>
          ) : null}
          {left.length > 0 ? (
            <Group {...group} files={left} staged={false} title="Not included">
              <TextButton onClick={() => setIncluded(true, left, project)}>Include all</TextButton>
              <MoreMenu
                label="More for files that are not included"
                items={() => {
                  const discardable = left.filter((file) => !gitFileIsConflicted(file))
                  return [
                    { label: 'Include all', icon: 'stage', onSelect: () => setIncluded(true, left, project) },
                    { type: 'separator' },
                    {
                      label: 'Discard all…',
                      icon: 'discard',
                      destructive: true,
                      disabled: discardable.length === 0 || project.gitBusy !== null,
                      onSelect: () => dialogs.discard(discardable, false),
                    },
                  ]
                }}
              />
            </Group>
          ) : null}
        </NearContext>
        {commitLog.length > 0 ? <RecentCommits project={project} log={commitLog} dialogs={dialogs} /> : null}
      </div>
      {status.files.length > 0 ? <CommitBox project={project} status={status} dialogs={dialogs} /> : null}
    </div>
  )
}

/** Scrolls the row into view, whether it is drawn or not. */
function revealRow(list: HTMLElement, staged: boolean, index: number): void {
  const rows = list.querySelector(`[data-rows="${staged ? 'ready' : 'left'}"]`)
  if (!rows) return
  const top = rows.getBoundingClientRect().top - list.getBoundingClientRect().top + list.scrollTop + index * (ROW_HEIGHT + ROW_GAP)
  const target = Math.max(Math.min(list.scrollTop, top - ROW_GAP), top + ROW_HEIGHT + ROW_GAP - list.clientHeight)
  if (target !== list.scrollTop) list.scrollTo({ top: target, behavior: prefersReducedMotion() ? 'auto' : 'smooth' })
}

function Header({ project, count, isBesideEditor }: { project: ProjectState; count: number; isBesideEditor: boolean }) {
  const busy = useProjectValue(project, (p) => p.gitBusy, null)
  const added = useProjectValue(project, (p) => p.lineChanges.added, 0)
  const removed = useProjectValue(project, (p) => p.lineChanges.removed, 0)
  return (
    <div className={styles.header}>
      <span className={styles.title}>Changes</span>
      {/* The rail's badge counts them beside the editor. */}
      {!isBesideEditor || count === 0 ? <span className={styles.fileCount}>{count === 0 ? 'No changes' : counted(count, 'file')}</span> : null}
      {busy !== null ? (
        <Tooltip content={busy}>
          <span className={styles.busy} role="img" aria-label={busy}>
            <BrailleSpinner size={11} tint="var(--text-secondary)" />
          </span>
        </Tooltip>
      ) : null}
      <span className={styles.spacer} />
      {count > 0 ? <LineCounts added={added} removed={removed} /> : null}
      {isBesideEditor ? <IconButton icon="externalLink" label="Open the Changes page" size={11.5} onClick={() => useApp.getState().setSidebarItem('changes')} /> : null}
    </div>
  )
}

function ErrorBanner({ error, onRetry }: { error: string; onRetry: () => void }) {
  return (
    <div className={styles.error} role="alert">
      <Icon name="warning" size={11} />
      <span className={styles.errorText}>{error}</span>
      <button type="button" className={styles.retry} onClick={onRetry}>
        Retry
      </button>
    </div>
  )
}

function TextButton({ onClick, children }: { onClick: () => void; children: string }) {
  return (
    <BareButton className={styles.textButton} onClick={onClick}>
      {children}
    </BareButton>
  )
}

function Heading({ title, count, children }: { title: string; count?: number; children?: ReactNode }) {
  return (
    <div className={styles.heading} role="group" aria-label={count === undefined ? title : `${title}, ${count}`}>
      <span className={styles.headingTitle}>{title}</span>
      {count === undefined ? null : <span className={styles.headingCount}>{count}</span>}
      <span className={styles.spacer} />
      {children}
    </div>
  )
}

// MARK: - Files

interface RowActions {
  project: ProjectState
  dialogs: ChangesDialogs
  onSelect: (row: Row) => void
  onToggle: (row: Row) => void
}

function Group({ files, staged, title, children, ...actions }: RowActions & { files: GitFileStatus[]; staged: boolean; title: string; children: ReactNode }) {
  const { project } = actions
  const cards = useProjectValue<readonly ChangeCard[] | null>(project, (p) => p.changeCards, null)
  const pending = useProjectValue<Record<string, boolean>>(project, (p) => p.pendingInclude, {})
  const selected = useProjectValue(project, (p) => (p.selectedChangeStaged === staged ? p.selectedChangePath : null), null)
  const cardsById = useMemo(() => new Map((cards ?? []).map((card) => [card.id, card])), [cards])
  const chunks: GitFileStatus[][] = []
  for (let start = 0; start < files.length; start += ROWS_PER_CHUNK) chunks.push(files.slice(start, start + ROWS_PER_CHUNK))
  return (
    <section className={[styles.group, staged ? styles.ready : ''].filter(Boolean).join(' ')}>
      <Heading title={title} count={files.length}>
        {children}
      </Heading>
      <div className={styles.rows} data-rows={staged ? 'ready' : 'left'}>
        {chunks.map((chunk, index) => (
          <Chunk key={index} count={chunk.length} initial={index === 0}>
            {() =>
              chunk.map((file) => {
                const id = changeCardId(file.path, staged)
                const card = cardsById.get(id)
                const diff = card ? changeCardFile(card) : null
                return (
                  <ChangeRow
                    key={id}
                    {...actions}
                    file={file}
                    staged={staged}
                    added={diff?.additions ?? file.insertions ?? null}
                    removed={diff?.deletions ?? file.deletions ?? null}
                    isIncluded={pending[id] ?? staged}
                    isSelected={file.path === selected}
                  />
                )
              })
            }
          </Chunk>
        ))}
      </div>
    </section>
  )
}

/** Some rows of a long list, drawn while they are near the screen. */
function Chunk({ count, initial, children }: { count: number; initial: boolean; children: () => ReactNode }) {
  const ref = useRef<HTMLDivElement>(null)
  const near = useIsNear(ref, initial)
  return (
    <div ref={ref} className={styles.rows} style={{ height: count * (ROW_HEIGHT + ROW_GAP) - ROW_GAP }}>
      {near ? children() : null}
    </div>
  )
}

interface ChangeRowProps extends RowActions, Row {
  added: number | null
  removed: number | null
  isIncluded: boolean
  isSelected: boolean
}

/** Every refresh of the status brings new, mostly equal, objects. */
function isSameRow(a: ChangeRowProps, b: ChangeRowProps): boolean {
  return (
    a.file.path === b.file.path &&
    a.file.status === b.file.status &&
    a.file.staged === b.file.staged &&
    a.staged === b.staged &&
    a.added === b.added &&
    a.removed === b.removed &&
    a.isIncluded === b.isIncluded &&
    a.isSelected === b.isSelected &&
    a.project === b.project &&
    a.dialogs === b.dialogs &&
    a.onSelect === b.onSelect &&
    a.onToggle === b.onToggle
  )
}

/** `ChangeRow`: checkbox, name and counts over "● Edited  services/api". Discard takes the place of the counts under the pointer. */
const ChangeRow = memo(function ChangeRow({ project, dialogs, file, staged, added, removed, isIncluded, isSelected, onSelect, onToggle }: ChangeRowProps) {
  const code = gitFileHalfCode(file, staged)
  const conflicted = gitFileIsConflicted(file)
  // The second row of a file that was edited again after it was ticked.
  const status = !staged && gitFileInIndex(file) ? 'More edits' : changesStatusLabel(code)
  const directory = directoryOf(file.path)
  const canDiscard = !staged && !conflicted
  return (
    <ContextMenu items={() => fileMenuItems(file, staged, project, dialogs)}>
      <div className={[styles.row, isSelected ? styles.selected : '', canDiscard ? styles.discardable : ''].filter(Boolean).join(' ')} onClick={() => onSelect({ file, staged })}>
        <CheckBox checked={isIncluded} onChange={() => onToggle({ file, staged })} label={`Include ${file.path}`} className={styles.checkbox} />
        <button type="button" tabIndex={-1} className={styles.rowText} aria-current={isSelected || undefined} aria-label={`${file.path}, ${status}, ${spokenLineCounts(added, removed)}`}>
          <span className={styles.rowLine}>
            <MiddleTruncate natural text={lastPathComponent(file.path)} className={styles.name} />
            <span className={styles.spacer} />
            <LineCounts added={added} removed={removed} weight={400} className={styles.counts} />
          </span>
          <span className={styles.rowStatus}>
            <span className={styles.dot} style={{ background: changesStatusTint(code) }} />
            <span>{status}</span>
            <span className={styles.directory}>
              <bdi>{directory}</bdi>
            </span>
          </span>
        </button>
        {canDiscard ? (
          <span className={styles.discard}>
            <IconButton
              icon="discard"
              label="Discard changes…"
              size={11}
              onClick={(event) => {
                event.stopPropagation()
                dialogs.discard([file], false)
              }}
            />
          </span>
        ) : null}
      </div>
    </ContextMenu>
  )
}, isSameRow)

// MARK: - Recent commits

function RecentCommits({ project, log, dialogs }: { project: ProjectState; log: readonly GitLogEntry[]; dialogs: ChangesDialogs }) {
  const unpushed = useProjectValue<readonly GitLogEntry[]>(project, (p) => p.unpushedCommits, [])
  return (
    <section className={styles.group}>
      <Heading title="Recent commits" />
      <div className={styles.rows}>
        {log.slice(0, 8).map((entry, index) => {
          const isUnpushed = unpushed.some((candidate) => candidate.hash === entry.hash)
          return (
            <ContextMenu
              key={entry.hash}
              items={[
                { label: 'Copy hash', icon: 'copy', onSelect: () => useApp.getState().copyToPasteboard(entry.hash) },
                { label: 'Copy message', icon: 'file', onSelect: () => useApp.getState().copyToPasteboard(entry.subject) },
                { type: 'separator' },
                index === 0 && log.length > 1 && { label: 'Undo commit…', icon: 'undo', onSelect: dialogs.undoCommit },
              ]}
            >
              <Tooltip
                content={
                  <>
                    {`${entry.short} · ${entry.author}`}
                    <br />
                    {entry.subject}
                  </>
                }
              >
                <div className={[styles.commit, isUnpushed ? styles.unpushed : ''].filter(Boolean).join(' ')}>
                  <span className={styles.subject}>{entry.subject}</span>
                  <span className={styles.age}>{isUnpushed ? 'Not pushed' : commitAge(entry.date)}</span>
                </div>
              </Tooltip>
            </ContextMenu>
          )
        })}
      </div>
    </section>
  )
}

/** "now", "5m", "2h", "3d", "6w", "2y". */
function commitAge(iso: string): string {
  const time = Date.parse(iso)
  if (Number.isNaN(time)) return ''
  const minutes = Math.floor(Math.max(0, Date.now() - time) / 60_000)
  if (minutes < 1) return 'now'
  if (minutes < 60) return `${minutes}m`
  if (minutes < 1440) return `${Math.floor(minutes / 60)}h`
  if (minutes < 20_160) return `${Math.floor(minutes / 1440)}d`
  if (minutes < 525_600) return `${Math.floor(minutes / 10_080)}w`
  return `${Math.floor(minutes / 525_600)}y`
}
