// Port of apps/macos/ContextAgent/Views/Composer/WorkspaceMenus.swift and of
// `PermissionProfileOption.menu` (Models/PermissionProfiles.swift): the lines
// of the menus under the composer (project, branch, permissions). The Changes
// page's branch button opens the same branch menu, the top bar the same
// permissions menu. Call them while rendering (or when the menu opens): they
// read the store as it is.

import type { MenuItem } from '../components/Menu'
import { revealLabel } from '../components/platform'
import type { GitRemoteBranch } from '../backend/types'
import { BYPASS_PERMISSION_PROFILE, permissionProfileOptions } from '../models/permissions'
import { recentProjectId, recentProjectIsRemote, RecentProjects } from '../models/recentProject'
import { useApp } from './app'
import { checkout } from './git'
import type { ProjectState } from './project'
import { recentProjectCards, selectedProject, topLevelProjects, worktreesOf } from './selectors'

/// `BranchMenu.entries`: the local branches, those only on a remote, and
/// "New branch…" (`newBranch` opens the caller's sheet). All off while the
/// agent works: the backend refuses to switch then. Call `loadBranches`
/// before the menu opens.
export function branchMenuItems(project: ProjectState, newBranch: () => void): MenuItem[] {
  const disabled = project.isRunning
  const { branches, branch: current } = project
  const items: MenuItem[] = [{ type: 'header', label: disabled ? 'Locked while the agent is working' : branches === null ? 'Loading branches…' : 'Branches' }]
  if (branches) {
    for (const { name } of branches.local) {
      items.push({
        id: `local/${name}`,
        label: name,
        icon: 'branch',
        checked: name === current,
        disabled,
        onSelect: () => {
          if (name !== current) void checkout(name, false, project)
        },
      })
    }
    const local = new Set(branches.local.map((branch) => branch.name))
    const byRemote = new Map<string, GitRemoteBranch[]>()
    for (const branch of branches.remote) {
      const remote = branch.name.slice(0, -(branch.short.length + 1))
      if (local.has(branch.short) || remote.length === 0) continue
      byRemote.set(remote, [...(byRemote.get(remote) ?? []), branch])
    }
    for (const [remote, only] of byRemote) {
      items.push({ type: 'header', label: `On ${remote}` })
      for (const branch of only) {
        items.push({ id: branch.name, label: branch.short, icon: 'branch', disabled, onSelect: () => void checkout(branch.short, false, project) })
      }
    }
  }
  items.push({ type: 'separator' }, { id: 'new-branch', label: 'New branch…', icon: 'stage', disabled, onSelect: newBranch })
  return items
}

const RECENT_COUNT = 5

/// `ProjectMenu.entries`: the open projects with their worktrees, a few
/// recent ones, and what can be done with the current folder. `isHome`: the
/// composer is the home screen's, whose draft comes along.
export function projectMenuItems(project: ProjectState, isHome: boolean): MenuItem[] {
  const app = useApp.getState()
  const items: MenuItem[] = [{ type: 'header', label: 'Open projects' }]
  for (const other of orderedProjects()) {
    items.push({
      id: other.id,
      label: other.isWorktree ? other.worktreeLabel : other.name,
      icon: other.isWorktree ? 'worktree' : other.isRemote ? 'remoteProject' : 'folder',
      note: other.hostLabel ?? undefined,
      checked: other.id === project.id,
      onSelect: () => {
        if (other.id === project.id) return
        app.selectProject(other.id, !isHome)
        app.showChat()
        if (isHome) app.moveDraft(project, other)
      },
    })
  }
  const open = new Set(app.projects.map((candidate) => candidate.key))
  const recents = recentProjectCards(app, RecentProjects.sorted())
    .filter((recent) => !open.has(recentProjectId(recent)))
    .slice(0, RECENT_COUNT)
  if (recents.length > 0) {
    items.push({ type: 'header', label: 'Recent' })
    for (const recent of recents) {
      items.push({
        id: `recent/${recentProjectId(recent)}`,
        label: recent.name,
        icon: recentProjectIsRemote(recent) ? 'remoteProject' : 'folder',
        note: recent.hostName ?? undefined,
        onSelect: () =>
          void (async () => {
            const opened = await app.openRecent(recent, { restoreSession: !isHome })
            if (opened && isHome) app.moveDraft(project, opened)
          })(),
      })
    }
  }
  items.push({ type: 'separator' }, { id: 'open-folder', label: 'Open another folder…', icon: 'projects', onSelect: () => void app.chooseProject() })
  if (!project.isRemote) items.push({ id: 'reveal', label: revealLabel, icon: 'reveal', onSelect: () => app.reveal(project.root, project, 'revealInFileManager') })
  items.push({ id: 'copy-path', label: 'Copy path', icon: 'copy', onSelect: () => app.copyToPasteboard(project.root) })
  return items
}

/** As the sidebar has them: the local ones, then each host's, each worktree under its project. */
function orderedProjects(): ProjectState[] {
  const app = useApp.getState()
  const hosts = new Set<string | null>([null, ...app.projects.map((project) => project.host?.id ?? null)])
  return [...hosts].flatMap((host) => topLevelProjects(app, host)).flatMap((project) => [project, ...worktreesOf(app, project)])
}

/// `PermissionProfileOption.menu`: Ask · Auto · Bypass (tinted as a warning),
/// the selected project's current one checked. Choosing one switches the mode
/// for the project's next runs (`permissions/set`).
export function permissionMenuItems(): MenuItem[] {
  const app = useApp.getState()
  const current = selectedProject(app)?.info.permission_profile
  if (current === undefined) return []
  return permissionProfileOptions(current).map((option) => ({
    id: option.id,
    label: option.title,
    icon: option.icon,
    tint: option.id === BYPASS_PERMISSION_PROFILE.id ? 'var(--warning)' : undefined,
    note: option.note,
    checked: option.id === current,
    onSelect: () => {
      app.focusComposer()
      if (option.id !== current) void app.setApprovalMode(option.id)
    },
  }))
}
