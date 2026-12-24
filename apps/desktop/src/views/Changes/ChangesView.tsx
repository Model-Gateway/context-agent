import { useCallback, useEffect, useMemo, useRef, type ReactNode } from 'react'
import { gitFileInIndex, gitFileIsConflicted, type GitFileStatus, type GitStatus } from '../../backend/types'
import { AppButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { CheckBox } from '../../components/CheckBox'
import { ContextMenu } from '../../components/ContextMenu'
import { EmptyPlaceholder } from '../../components/EmptyPlaceholder'
import { LineCounts } from '../../components/LineCounts'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { Tooltip } from '../../components/Tooltip'
import { changeCardFile, type ChangeCard, type ChangeScrollRequest } from '../../models/changeCard'
import { useProjectValue } from '../../state/app'
import { ChatState } from '../../state/chat'
import { loadCommitLog, pull, refreshChanges, setIncluded, showChangesPage } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { fileType, Icon, type IconName } from '../../theme/icons'
import { BranchMenu } from '../Composer/WorkspaceMenus'
import { ChangeListPane } from './ChangeListPane'
import { fileMenuItems, useChangesDialogs, type ChangesDialogs } from './changesDialogs'
import { changesStatusLabel, counted, lastPathComponent } from './changesStatus'
import { DiffPage } from './DiffPage'
import { useIsNear, useWidthValue } from './measure'
import { MoreMenu } from './MoreMenu'
import styles from './ChangesView.module.css'

// Port of apps/macos/ContextAgent/Views/Changes/ChangesView.swift: check the
// files, write a message, commit. The list on the left ticks files in and out
// of the commit (git's index) with the commit box under it; the page on the
// right shows every file's diff as a card (`DiffPage`) under the branch bar.
// The actions are in state/git.ts; the store refreshes the status on
// `file_changed` / `task/finished`.

/** `ChangesView`: the Changes tab. */
export function ChangesView({ project }: { project: ProjectState }) {
  useEffect(() => showChangesPage(project), [project])
  useCommitLog(project)
  return (
    <div className={styles.view}>
      <StatusGate project={project} notGit="Changes shows what is different since your last commit, so it needs a project that uses git.">
        {(status) => <Split project={project} status={status} />}
      </StatusGate>
    </div>
  )
}

/** The log again whenever the agent or a terminal committed, fetched or switched branches. */
function useCommitLog(project: ProjectState): void {
  const place = useProjectValue(project, ({ gitStatus: status }) => JSON.stringify([status?.branch, status?.head, status?.upstream, status?.ahead]), '')
  useEffect(() => {
    void loadCommitLog(project)
  }, [project, place])
}

/** What both panes show around the changes: no repository, an error, or the first load. */
function StatusGate({ project, notGit, children }: { project: ProjectState; notGit: string; children: (status: GitStatus) => ReactNode }) {
  const isGitRepository = useProjectValue(project, (p) => p.isGitRepository, false)
  const status = useProjectValue(project, (p) => p.gitStatus, null)
  const error = useProjectValue(project, (p) => p.gitError, null)
  if (!isGitRepository) return <EmptyPlaceholder icon="changes" title="Not a git repository" subtitle={notGit} />
  if (status) return children(status)
  if (error !== null) {
    return <EmptyPlaceholder icon="warning" title="Couldn’t read the changes" subtitle={error} actionTitle="Retry" onAction={() => void project.refreshGit()} />
  }
  return <LoadingNote text="Reading changes…" />
}

function LoadingNote({ text }: { text: string }) {
  return (
    <div className={styles.loading}>
      <BrailleSpinner size={16} />
      {text}
    </div>
  )
}

/// `ChangesSidePane`: the list without the diffs, for the editor's left pane:
/// a click opens the file in the editor beside it.
export function ChangesSidePane({ project }: { project: ProjectState }) {
  const [dialogs, sheets] = useChangesDialogs(project)
  useEffect(() => void project.refreshGit(), [project])
  useCommitLog(project)
  return (
    <>
      <StatusGate project={project} notGit="Changes needs a project that uses git.">
        {(status) => <ChangeListPane project={project} status={status} dialogs={dialogs} isBesideEditor />}
      </StatusGate>
      {sheets}
    </>
  )
}

/** The list is 320 px when the pane has room and narrows to 256 px with both sidebars open in a small window. */
function listWidth(pane: number): number {
  return pane > 0 ? Math.min(320, Math.max(256, Math.round(pane * 0.4))) : 320
}

function Split({ project, status }: { project: ProjectState; status: GitStatus }) {
  const ref = useRef<HTMLDivElement>(null)
  const width = useWidthValue(ref, 320, listWidth)
  const [dialogs, sheets] = useChangesDialogs(project)
  return (
    <div ref={ref} className={styles.split}>
      <div className={styles.list} style={{ width }}>
        <ChangeListPane project={project} status={status} dialogs={dialogs} />
      </div>
      <div className={styles.page}>
        <BranchBar project={project} status={status} dialogs={dialogs} />
        <div className={styles.diffs}>{status.files.length === 0 ? <CleanPage project={project} status={status} dialogs={dialogs} /> : <Diffs project={project} dialogs={dialogs} />}</div>
      </div>
      {sheets}
    </div>
  )
}

function Diffs({ project, dialogs }: { project: ProjectState; dialogs: ChangesDialogs }) {
  const cards = useProjectValue<readonly ChangeCard[] | null>(project, (p) => p.changeCards, null)
  const error = useProjectValue(project, (p) => p.changeCardsError, null)
  const scrollRequest = useProjectValue<ChangeScrollRequest | null>(project, (p) => p.changeScroll, null)
  const onLoad = useCallback((card: ChangeCard) => void project.showChangeCard(card), [project])
  const header = useCallback(
    (card: ChangeCard, collapsed: boolean, onToggle: () => void) => <CardHeader project={project} card={card} isCollapsed={collapsed} dialogs={dialogs} onToggle={onToggle} />,
    [project, dialogs],
  )
  if (cards && cards.length > 0) return <DiffPage cards={cards} scrollRequest={scrollRequest} onLoad={onLoad} header={header} />
  if (error !== null) {
    return <EmptyPlaceholder icon="warning" title="Couldn’t load the changes" subtitle={error} actionTitle="Retry" onAction={() => void project.loadChangeCards()} />
  }
  return <LoadingNote text="Loading changes…" />
}

// MARK: - Branch bar

/** "Up to date with origin", "1 commit to push"… */
function syncText(status: GitStatus): string {
  if (status.branch == null) return 'Not on a branch'
  if ((status.remotes ?? []).length === 0) return 'No remote'
  if (status.upstream == null) return 'Not published yet'
  const ahead = status.ahead ?? 0
  const behind = status.behind ?? 0
  if (ahead > 0 && behind > 0) return `${ahead} to push, ${behind} to pull`
  if (ahead > 0) return `${counted(ahead, 'commit')} to push`
  if (behind > 0) return `${counted(behind, 'commit')} to pull`
  return `Up to date with ${remoteOf(status.upstream)}`
}

/** `origin` of `origin/main`. */
function remoteOf(upstream: string): string {
  return upstream.split('/').find((part) => part.length > 0) ?? upstream
}

function BranchBar({ project, status, dialogs }: { project: ProjectState; status: GitStatus; dialogs: ChangesDialogs }) {
  const busy = useProjectValue(project, (p) => p.gitBusy !== null, false)
  const ref = useRef<HTMLDivElement>(null)
  // A narrow bar keeps the branch and drops the rest's words.
  const room = useWidthValue(ref, 'all', (width) => (width > 520 ? 'all' : width > 400 ? 'sync' : 'none'))
  const labels = room === 'all'
  const hasRemote = (status.remotes ?? []).length > 0
  const upstream = status.upstream ?? null
  const sync = <span className={styles.sync}>{syncText(status)}</span>

  const button = (title: string, icon: IconName, help: string, disabled: boolean, onClick: () => void) => (
    <Tooltip content={labels ? help : `${title}: ${help}`}>
      <AppButton height={28} icon={icon} disabled={disabled} aria-label={title} className={styles.barButton} onClick={onClick}>
        {labels ? title : null}
      </AppButton>
    </Tooltip>
  )

  return (
    <div ref={ref} className={styles.bar}>
      <BranchMenu
        project={project}
        minWidth={250}
        help="Switch branches"
        aria-label={`Switch branches, now on ${status.branch ?? 'no branch'}`}
        className={styles.branch}
      >
        <Icon name="branch" size={12} className={styles.branchIcon} />
        <MiddleTruncate natural text={status.branch ?? 'No branch'} />
        <Icon name="chevronDown" size={9} className={styles.branchChevron} />
      </BranchMenu>
      {room === 'none' ? null : upstream === null ? sync : <Tooltip content={`Compared with ${upstream}, as of the last refresh`}>{sync}</Tooltip>}
      <span className={styles.spacer} />
      {button('Refresh', 'refresh', hasRemote ? 'Check for new commits and reload the changes' : 'Reload the changes', busy, () => void refreshChanges(project))}
      <ContextMenu
        disabled={busy || upstream === null}
        items={[
          { label: 'Pull', icon: 'arrowDown', onSelect: () => void pull(false, project) },
          { label: 'Pull and rebase', icon: 'arrowDown', onSelect: () => void pull(true, project) },
        ]}
      >
        {button('Pull', 'arrowDown', upstream === null ? 'This branch isn’t on a remote yet' : `Get new commits from ${upstream} (right-click to rebase)`, busy || upstream === null, () => void pull(false, project))}
      </ContextMenu>
      {button('Push', 'send', 'Send your commits to the remote', busy || status.branch == null || status.head == null, dialogs.push)}
    </div>
  )
}

// MARK: - Cards

interface CardHeaderProps {
  project: ProjectState
  card: ChangeCard
  isCollapsed: boolean
  dialogs: ChangesDialogs
  onToggle: () => void
}

/** `CardHeader`: fold, path, counts, Include and "…". What does not fit goes by the card's width, in the stylesheet. */
function CardHeader({ project, card, isCollapsed, dialogs, onToggle }: CardHeaderProps) {
  const ref = useRef<HTMLDivElement>(null)
  const near = useIsNear(ref, false)
  const diff = changeCardFile(card)
  const name = lastPathComponent(card.path)
  const cut = card.path.lastIndexOf(name)
  return (
    <div ref={ref} className={styles.cardHeader}>
      <Tooltip
        content={
          diff?.renamedFrom != null ? (
            <>
              {card.path}
              <br />
              {`Renamed from ${diff.renamedFrom}`}
            </>
          ) : (
            card.path
          )
        }
      >
        <button type="button" className={styles.fold} aria-expanded={!isCollapsed} aria-label={`${card.path}, ${changesStatusLabel(card.code)}`} onClick={onToggle}>
          <Icon name="chevronDown" size={10} className={[styles.foldChevron, isCollapsed ? styles.folded : ''].filter(Boolean).join(' ')} />
          <Icon name={fileType(card.path)} size={13} className={styles.fileIcon} />
          <span className={styles.path}>
            <bdi data-row="">
              {card.path.slice(0, cut)}
              <span className={styles.fileName}>{card.path.slice(cut)}</span>
            </bdi>
          </span>
          <LineCounts added={diff?.additions} removed={diff?.deletions} className={styles.counts} />
          {near ? <EditedAgain project={project} card={card} /> : null}
        </button>
      </Tooltip>
      {near ? <CardActions project={project} card={card} dialogs={dialogs} /> : null}
    </div>
  )
}

function useCardFile(project: ProjectState, card: ChangeCard): GitFileStatus | null {
  const files = useProjectValue(project, (p) => p.gitStatus?.files ?? null, null)
  return useMemo(() => files?.find((file) => file.path === card.path) ?? null, [files, card.path])
}

function EditedAgain({ project, card }: { project: ProjectState; card: ChangeCard }) {
  const file = useCardFile(project, card)
  if (card.staged || !file || !gitFileInIndex(file) || gitFileIsConflicted(file)) return null
  return <span className={styles.editedAgain}>Edited again after you included it</span>
}

function CardActions({ project, card, dialogs }: { project: ProjectState; card: ChangeCard; dialogs: ChangesDialogs }) {
  const file = useCardFile(project, card)
  const isIncluded = useProjectValue(project, (p) => p.pendingInclude[card.id] ?? card.staged, card.staged)
  return (
    <>
      <CheckBox checked={isIncluded} label="Include" showsLabel className={styles.include} onChange={(included) => file && setIncluded(included, [file], project, card.staged)} />
      {file ? <MoreMenu label="More for this file" items={() => fileMenuItems(file, card.staged, project, dialogs)} /> : null}
    </>
  )
}

// MARK: - Clean

/** `CleanPage`: nothing to commit: what is left to do is push. */
function CleanPage({ project, status, dialogs }: { project: ProjectState; status: GitStatus; dialogs: ChangesDialogs }) {
  const busy = useProjectValue(project, (p) => p.gitBusy !== null, false)
  const commits = useProjectValue(project, (p) => p.commitLog.length, 0)
  const ahead = status.ahead ?? 0
  const hasHead = status.head != null
  const canPublish = hasHead && status.branch != null && status.upstream == null && (status.remotes ?? []).length > 0
  return (
    <div className={styles.clean}>
      <Icon name={hasHead ? 'check' : 'file'} size={24} className={hasHead ? styles.done : styles.nothing} />
      <div className={styles.cleanTitle}>{hasHead ? 'Everything is committed' : 'No changes yet'}</div>
      <div className={styles.cleanDetail}>{cleanDetail(status)}</div>
      {ahead > 0 || canPublish ? (
        <div className={styles.cleanButtons}>
          {ahead > 0 && commits > 1 ? (
            <AppButton disabled={busy} onClick={dialogs.undoCommit}>
              Undo commit
            </AppButton>
          ) : null}
          <AppButton kind="primary" disabled={busy} onClick={dialogs.push}>
            {ahead > 0 ? `Push ${counted(ahead, 'commit')}` : 'Publish branch'}
          </AppButton>
        </div>
      ) : null}
    </div>
  )
}

function cleanDetail(status: GitStatus): string {
  const ahead = status.ahead ?? 0
  const behind = status.behind ?? 0
  const branch = status.branch ?? 'this commit'
  const remote = status.upstream != null ? remoteOf(status.upstream) : 'the remote'
  if (status.head == null) return 'Files you or the agent add show up here.'
  if (ahead === 1) return `“${ChatState.clip(status.head_subject ?? '', 60)}” is on ${branch}, but not on ${remote} yet.`
  if (ahead > 1) return `${ahead} commits are on ${branch}, but not on ${remote} yet.`
  if (status.upstream == null) {
    return (status.remotes ?? []).length > 0 && status.branch != null ? `${branch} is only on this computer so far.` : `Your work is saved on ${branch}.`
  }
  if (behind > 0) return `${remote} has ${counted(behind, 'newer commit')}. Pull to get ${behind === 1 ? 'it' : 'them'}.`
  return `${branch} is up to date with ${remote}.`
}
