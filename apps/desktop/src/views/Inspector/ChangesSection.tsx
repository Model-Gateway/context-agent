import { useState } from 'react'
import { AppButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { ConfirmDialog } from '../../components/dialogs'
import { LineCounts } from '../../components/LineCounts'
import type { MenuItems } from '../../components/Menu'
import { Tooltip } from '../../components/Tooltip'
import { useApp, useProjectValue } from '../../state/app'
import { pull } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { parentProject } from '../../state/selectors'
import { mergeWorktree } from '../../state/worktrees'
import { PushSheet } from '../Changes/GitSheets'
import { InspectorFormat, InspectorHeading, InspectorMenu, InspectorNote, InspectorSection } from './InspectorSection'
import styles from './ChangesSection.module.css'

/**
 * The selected project's uncommitted files, with Commit…; pushing, pulling
 * and merging a worktree are in the "…" menu (ChangesSection.swift).
 */
export function ChangesSection({ project }: { project: ProjectState }) {
  const [pushSheet, setPushSheet] = useState(false)
  const [confirmMerge, setConfirmMerge] = useState(false)
  const status = useProjectValue(project, (p) => p.gitStatus, null)
  const fileCount = useProjectValue(project, (p) => p.dirtyCount, 0)
  const branch = useProjectValue(project, (p) => p.branch, null)
  const busy = useProjectValue(project, (p) => p.gitBusy, null)
  const error = useProjectValue(project, (p) => p.gitError, null)
  const worktreeLabel = useProjectValue(project, (p) => (p.isWorktree ? p.worktreeLabel : null), null)
  const parentBranch = useApp((state) => {
    const parent = parentProject(state, project)
    return parent?.branch ?? parent?.name ?? 'parent'
  })
  const running = useApp((state) => project.isRunning || (parentProject(state, project)?.isRunning ?? false))

  const ahead = status?.ahead ?? 0
  const behind = status?.behind ?? 0
  const isPublished = status?.upstream != null
  // Ahead of the upstream, or a branch with a remote but no upstream yet.
  const canPush = status?.branch != null && (status.remotes ?? []).length > 0 && (!isPublished || ahead > 0)
  const sync = canPush && !isPublished ? 'This branch isn’t on a remote yet' : syncText(ahead, behind)

  const menu = (): MenuItems => [
    { label: 'Open Changes', icon: 'changes', onSelect: () => useApp.getState().setSidebarItem('changes') },
    { type: 'separator' },
    {
      label: isPublished || !canPush ? 'Push…' : 'Publish branch…',
      icon: 'push',
      note: ahead > 0 ? `${ahead}` : undefined,
      disabled: busy !== null || !canPush,
      onSelect: () => setPushSheet(true),
    },
    { label: 'Pull', icon: 'pull', note: behind > 0 ? `${behind}` : undefined, disabled: busy !== null || behind === 0, onSelect: () => void pull(false, project) },
    worktreeLabel !== null && {
      label: `Merge into ${parentBranch}…`,
      icon: 'merge',
      note: fileCount > 0 ? 'Commit first' : undefined,
      // A merge touches both checkouts and needs a clean worktree.
      disabled: busy !== null || fileCount > 0 || running,
      onSelect: () => setConfirmMerge(true),
    },
  ]

  return (
    <InspectorSection>
      <InspectorHeading title="Changes">
        {busy !== null ? (
          <Tooltip content={busy}>
            <span className={styles.busy} role="img" aria-label={busy}>
              <BrailleSpinner size={11} tint="var(--text-secondary)" />
            </span>
          </Tooltip>
        ) : null}
        <InspectorMenu label="Changes options" items={menu} />
      </InspectorHeading>
      {fileCount === 0 ? <InspectorNote>{`No changes${onBranch(branch)}`}</InspectorNote> : <Summary project={project} fileCount={fileCount} branch={branch} busy={busy !== null} />}
      {sync !== null ? <InspectorNote>{sync}</InspectorNote> : null}
      {error !== null ? <InspectorNote tint="var(--danger)">{error}</InspectorNote> : null}
      <PushSheet project={project} open={pushSheet} onClose={() => setPushSheet(false)} />
      <ConfirmDialog
        open={confirmMerge}
        title={`Merge “${worktreeLabel ?? ''}” into ${parentBranch}?`}
        message={`The branch is merged into ${parentBranch} with a merge commit; a conflict leaves ${parentBranch} untouched. “Merge and remove worktree” also deletes the checkout and the branch.`}
        buttons={[{ label: 'Merge and remove worktree' }, { label: 'Merge' }]}
        onAnswer={(index) => {
          setConfirmMerge(false)
          if (index !== null) void mergeWorktree(project, index === 0)
        }}
      />
    </InspectorSection>
  )
}

/** "4 files on main   +66 −5  [Commit…]" */
function Summary({ project, fileCount, branch, busy }: { project: ProjectState; fileCount: number; branch: string | null; busy: boolean }) {
  const added = useProjectValue(project, (p) => p.lineChanges.added, 0)
  const removed = useProjectValue(project, (p) => p.lineChanges.removed, 0)
  const files = InspectorFormat.count(fileCount, 'file')
  const commit = () => {
    project.update((p) => {
      p.wantsCommitFocus = true
    })
    useApp.getState().setSidebarItem('changes')
  }
  return (
    <div className={styles.summary}>
      <Tooltip content={files + onBranch(branch)}>
        <span className={styles.files}>
          <span className={styles.short} aria-hidden="true">
            {files}
          </span>
          <span className={styles.strut} />
          <span className={styles.full}>{files + onBranch(branch)}</span>
        </span>
      </Tooltip>
      <LineCounts added={added} removed={removed} />
      <Tooltip content="Check the files and commit them on the Changes page">
        <AppButton height={26} disabled={busy} onClick={commit}>
          Commit…
        </AppButton>
      </Tooltip>
    </div>
  )
}

function onBranch(branch: string | null): string {
  return branch === null ? '' : ` on ${branch}`
}

/** What the menu has to send or fetch: "2 commits to push, 1 to pull". */
function syncText(ahead: number, behind: number): string | null {
  if (ahead > 0) return `${InspectorFormat.count(ahead, 'commit')} to push${behind > 0 ? `, ${behind} to pull` : ''}`
  return behind > 0 ? `${InspectorFormat.count(behind, 'commit')} to pull` : null
}
