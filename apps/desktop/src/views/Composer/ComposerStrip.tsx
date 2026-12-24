// Port of apps/macos/ContextAgent/Views/Composer/ComposerStrip.swift.

import type { MouseEvent } from 'react'
import { MenuButton } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { ProgressRing } from '../../components/ProgressRing'
import { Tooltip } from '../../components/Tooltip'
import { approvalModeLabel, BYPASS_PERMISSION_PROFILE, permissionProfileIcon } from '../../models/permissions'
import { useApp, useProjectValue } from '../../state/app'
import type { ProjectState } from '../../state/project'
import { permissionMenuItems, projectMenuItems } from '../../state/workspaceMenus'
import { Icon, type IconName } from '../../theme/icons'
import { useIsCompactChat } from '../Chat/compactChat'
import { BranchMenu } from './WorkspaceMenus'
import styles from './ComposerStrip.module.css'

/** A press on a control of the composer leaves the caret where it is, as on macOS. */
export function keepFocus(event: MouseEvent<HTMLElement>): void {
  // Not in a sheet or menu opened from here: its events bubble through React too.
  if (event.target instanceof Node && event.currentTarget.contains(event.target)) event.preventDefault()
}

export interface ComposerStripProps {
  project: ProjectState
  /// The home screen's composer; a chat's is at the bottom of the window
  /// and opens its menus upwards.
  isHome: boolean
}

/// `ComposerStrip`: the slim strip attached under the composer's card: which
/// project and branch the agent works in, each with a menu to switch, the
/// index while it is being built or has failed, and at the right how much the
/// agent may do on its own. In the editor's side pane the project's name is on
/// screen already, so only its branch shows.
export function ComposerStrip({ project, isHome }: ComposerStripProps) {
  const isCompact = useIsCompactChat()
  const branch = useProjectValue(project, (p) => p.branch, null) || null
  const profile = useProjectValue(project, (p) => p.info.permission_profile, '')
  // `project` changes in place: these follow the fields drawn below.
  const isRepository = useProjectValue(project, (p) => p.isGitRepository, false)
  const isWorktree = useProjectValue(project, (p) => p.isWorktree, false)
  const permission = approvalModeLabel(profile)
  const placement = isHome ? 'below' : 'above'
  return (
    <div className={styles.strip} role="group" aria-label="Project and permissions" onMouseDown={keepFocus}>
      {isCompact ? null : (
        <MenuButton
          items={() => projectMenuItems(project, isHome)}
          placement={placement}
          minWidth={240}
          help={`${project.locationLabel} · switch projects`}
          aria-label={`Working in ${project.name}, switch projects`}
          className={styles.item}
        >
          <Glyph name={project.isRemote ? 'remoteProject' : 'folder'} />
          <MiddleTruncate text={project.name} natural />
        </MenuButton>
      )}
      {isRepository ? (
        <BranchMenu
          project={project}
          placement={placement}
          minWidth={240}
          help={`${branch !== null ? `Branch ${branch}` : 'Not on a branch'}${isWorktree ? ', in its own worktree' : ''} · switch branches`}
          aria-label={`On ${branch ?? 'no branch'}, switch branches`}
          className={styles.item}
        >
          <Glyph name={isWorktree ? 'worktree' : 'branch'} />
          <MiddleTruncate text={branch ?? 'No branch'} natural />
        </BranchMenu>
      ) : null}
      <IndexState project={project} isCompact={isCompact} />
      <span className={styles.space} />
      <MenuButton
        items={permissionMenuItems}
        placement={placement}
        align="end"
        minWidth={300}
        help="What the agent may do without asking"
        aria-label={`Permissions ${permission}`}
        className={[styles.item, styles.permissions, profile === BYPASS_PERMISSION_PROFILE.id ? styles.bypass : ''].filter(Boolean).join(' ')}
      >
        <Glyph name={permissionProfileIcon(profile)} />
        {permission}
        <Icon name="chevronDown" size={9} className={styles.chevron} />
      </MenuButton>
    </div>
  )
}

function Glyph({ name }: { name: IconName }) {
  return (
    <span className={styles.glyph}>
      <Icon name={name} size={10.5} />
    </span>
  )
}

/** Nothing once the index is ready. */
function IndexState({ project, isCompact }: { project: ProjectState; isCompact: boolean }) {
  const indexing = useProjectValue(project, (p) => p.isIndexing, false)
  const failed = useProjectValue(project, (p) => p.hasIndexError, false)
  const summary = useProjectValue(project, (p) => p.indexSummary, '')
  const fraction = useProjectValue(project, (p) => p.indexFraction, null)
  if (indexing) {
    return (
      <Tooltip content={`${summary} · the agent can already work`}>
        <span className={styles.index} role="img" aria-label={summary}>
          <ProgressRing fraction={fraction} size={11} lineWidth={1.5} tint="var(--text-tertiary)" />
          {isCompact ? null : <span className={styles.indexText}>{summary}</span>}
        </span>
      </Tooltip>
    )
  }
  if (!failed) return null
  return (
    <Tooltip content={`${summary} · click to rebuild the index`}>
      <button
        type="button"
        className={`${styles.index} ${styles.indexFailed}`}
        aria-label="Indexing failed, rebuild the index"
        onClick={() => void useApp.getState().rebuildIndex()}
      >
        <Glyph name="warning" />
        {isCompact ? null : <span className={styles.indexText}>Indexing failed. Try again</span>}
      </button>
    </Tooltip>
  )
}
