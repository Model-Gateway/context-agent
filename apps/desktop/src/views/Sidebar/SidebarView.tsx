import { useMemo, useState } from 'react'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { Button } from '../../components/Button'
import { IconButton } from '../../components/IconButton'
import { MenuButton, type MenuItem } from '../../components/Menu'
import { Tooltip } from '../../components/Tooltip'
import { usePref } from '../../models/preferences'
import { lastPathComponent, pinnedRecentProjects, recentProjectId, RecentProjects, type RecentProject } from '../../models/recentProject'
import type { Unseen } from '../../models/reducer'
import { arrange, CHAT_LIMIT, moveSidebarChat, moveSidebarProject, projectOrderKey } from '../../models/sidebarOrder'
import { isProjectTab, restoreRank, useApp, type AppStore } from '../../state/app'
import type { ChatState } from '../../state/chat'
import type { ProjectState } from '../../state/project'
import { hiddenWorktrees, isCollapsed, parentProject, pendingProjectPaths, pendingProjectPathsOn, selectedProject, topLevelProjects, visibleWorktrees, worktreesOf } from '../../state/selectors'
import { useGateway, type GatewayStore } from '../../state/gateway'
import { Icon } from '../../theme/icons'
import { SETTINGS_TABS, settingsTabTitle } from '../Settings/SettingsView'
import { RemoteHostsSection } from './HostRows'
import { NavRow, OpeningProjectRow, PinnedRecentRow, PROJECT_LIMIT, ProjectRow, SessionRow, SessionRowsSkeleton, ShowMoreRow, SidebarSectionHeader, splitFold, WorktreeRow, type SessionIndicator } from './SidebarRows'
import { ReorderableRows, ROW_HEIGHT, ROW_SPACING, type ReorderableRow } from './SidebarReorder'
import styles from './SidebarView.module.css'

/**
 * `SidebarView` (Views/Sidebar/SidebarView.swift): the left pane under the
 * top bar: the fixed navigation rows, the "Projects" section (open local
 * projects with their worktrees, folders still opening, then pinned recents
 * that are not open), the "Remote" section (every configured SSH host with
 * its projects beneath it, HostRows.tsx), the "Chats" section (the selected
 * project's chats) and the account button at the bottom.
 */
export function SidebarView() {
  return (
    <nav className={styles.sidebar} aria-label="Sidebar">
      <Navigation />
      <div className={styles.scroll}>
        <div className={styles.sections}>
          <ProjectsSection />
          <RemoteHostsSection />
          <ChatsSection />
        </div>
      </div>
      <div className={styles.accountSlot}>
        <AccountButton />
      </div>
    </nav>
  )
}

// MARK: - Navigation

/// New chat · Projects · Apps (Changes and Project live in the top bar's tabs
/// only). The start screen comes first while no project is open; with one it
/// is in the account row's menu.
function Navigation() {
  const sidebarItem = useApp((state) => state.sidebarItem)
  const hasProject = useApp((state) => selectedProject(state) !== null)
  const newChatSelected = useApp((state) => state.sidebarItem === 'chat' && state.selectedSessionId === null)
  return (
    <div className={styles.navigation}>
      {hasProject ? null : <NavRow icon="welcome" title="Welcome" isSelected={sidebarItem === 'welcome'} onSelect={selectWelcome} />}
      <NavRow icon="newChat" title="New chat" isSelected={newChatSelected && hasProject} isEnabled={hasProject} onSelect={newChat} />
      <NavRow icon="projects" title="Projects" isSelected={sidebarItem === 'projects'} onSelect={selectProjects} />
      <NavRow icon="apps" title="Apps" isSelected={sidebarItem === 'apps'} onSelect={selectApps} />
    </div>
  )
}

function selectWelcome() {
  useApp.getState().setSidebarItem('welcome')
}

function newChat() {
  useApp.getState().newChat()
}

function selectProjects() {
  useApp.getState().setSidebarItem('projects')
}

function selectApps() {
  useApp.getState().setSidebarItem('apps')
}

// MARK: - Projects

/** An open project with the worktree rows under it, or a folder still opening. */
type ProjectEntry = { kind: 'open'; project: ProjectState } | { kind: 'opening'; path: string }

/// Open local projects with the local folders still opening slotted in at
/// their remembered launch position (new opens go last), so rows fill in
/// place. Projects on hosts are listed by the Remote section.
function projectEntries(state: AppStore): ProjectEntry[] {
  const entries: ProjectEntry[] = topLevelProjects(state, null).map((project) => ({ kind: 'open', project }))
  for (const path of pendingProjectPathsOn(state, null)) {
    const rank = restoreRank(path)
    const index = entries.findIndex((entry) => restoreRank(entry.kind === 'open' ? entry.project.root : entry.path) > rank)
    entries.splice(index < 0 ? entries.length : index, 0, { kind: 'opening', path })
  }
  return entries
}

/// Everything the Projects section draws, as one string: the section
/// re-renders only when it changes, not on every streamed event.
function projectsSignature(state: AppStore): string {
  const parts: string[] = [state.selectedProjectId ?? '', state.connection.kind]
  for (const entry of projectEntries(state)) {
    if (entry.kind === 'opening') {
      parts.push(`o:${entry.path}`)
      continue
    }
    const project = entry.project
    const hidden = hiddenWorktrees(state, project)
    parts.push(
      `p:${project.id}:${project.name}:${project.branch ?? ''}:${project.isRunning}:${project.unseenCount}:${worktreesOf(state, project).length}:${isCollapsed(project)}`,
      hidden.map((worktree) => `${worktree.isRunning}:${worktree.unseenCount}`).join(','),
    )
    for (const worktree of visibleWorktrees(state, project)) {
      const parent = parentProject(state, worktree)
      parts.push(
        `w:${worktree.id}:${worktree.worktreeLabel}:${worktree.branch ?? ''}:${worktree.root}:${worktree.isRunning}:${worktree.dirtyCount}:${worktree.unseenCount}:${parent?.branch ?? parent?.name ?? ''}:${parent?.isRunning ?? false}`,
      )
    }
  }
  return parts.join('|')
}

function ProjectsSection() {
  const signature = useApp(projectsSignature)
  const recents = usePref('recents')
  const order = usePref('projectOrder')
  const [headerHovering, setHeaderHovering] = useState(false)
  const ready = useApp((state) => state.connection.kind === 'ready')
  const showsAll = useApp((state) => state.showsAllProjects)

  // `signature` stands for everything read from the store below.
  const content = useMemo(() => {
    const state = useApp.getState()
    const entries = projectEntries(state)
    const open = new Set([...state.projects.map((project) => project.key), ...state.openingProjectPaths])
    const pinned = pinnedRecentProjects(recents).filter((recent) => recent.hostId === null && !open.has(recent.path))
    return { entries, pinned, state }
  }, [signature, recents])

  const { entries, pinned, state } = content
  const natural: SidebarEntry[] = [...entries, ...pinned.map((recent) => ({ kind: 'pinned' as const, recent }))]
  const rows = arrange(natural, order[projectOrderKey(null)] ?? [], entryKey)
  if (rows.length === 0) return null
  // The selected project, or the one holding the selected worktree, never folds away.
  const fold = splitFold(rows, PROJECT_LIMIT, (row) => checkouts(state, row).some((project) => project.id === state.selectedProjectId))
  const hidden = fold.hidden.flatMap((row) => checkouts(state, row))
  const folded = !showsAll && fold.hidden.length > 0
  const draw = (entry: SidebarEntry): ReorderableRow => {
    const id = entryKey(entry)
    switch (entry.kind) {
      case 'pinned':
        return { id, height: ROW_HEIGHT, content: <PinnedRecentRow recent={entry.recent} ready={ready} /> }
      case 'opening':
        return {
          id,
          height: ROW_HEIGHT,
          content: (
            <div data-no-reorder="">
              <OpeningProjectRow path={entry.path} name={RecentProjects.item(entry.path)?.name ?? lastPathComponent(entry.path)} />
            </div>
          ),
        }
      case 'open':
        return {
          id,
          height: ROW_HEIGHT + visibleWorktrees(state, entry.project).length * (ROW_HEIGHT + ROW_SPACING),
          content: <ProjectWithWorktrees project={entry.project} state={state} recentsPinned={isPinned(recents, entry.project.root)} />,
        }
    }
  }
  return (
    <>
      <SidebarSectionHeader
        title="Projects"
        onHoverChange={setHeaderHovering}
        trailing={
          <span className={[styles.headerButton, headerHovering ? styles.headerButtonShown : ''].filter(Boolean).join(' ')}>
            <IconButton icon="newChat" label="Open a project…" size={11} disabled={!ready} onClick={() => void useApp.getState().chooseProject()} />
          </span>
        }
      />
      <ReorderableRows
        rows={(folded ? fold.shown : rows).map(draw)}
        lastTarget={folded ? PROJECT_LIMIT - 1 : null}
        onMove={(id, index) => moveSidebarProject(rows.map(entryKey), id, index, null)}
      />
      {fold.hidden.length > 0 ? (
        <ShowMoreRow
          hiddenCount={fold.hidden.length}
          isExpanded={showsAll}
          noun="projects"
          indented
          showsSpinner={hidden.some((project) => project.isRunning)}
          unseenCount={hidden.reduce((sum, project) => sum + project.unseenCount, 0)}
          onToggle={() => useApp.getState().toggleAllProjects()}
        />
      ) : null}
    </>
  )
}

/** A row of the section: a project entry, or a pinned recent that is not open. */
type SidebarEntry = ProjectEntry | { kind: 'pinned'; recent: RecentProject }

/** `SidebarProjectEntry.key`: what the order is remembered by. */
function entryKey(entry: SidebarEntry): string {
  switch (entry.kind) {
    case 'open':
      return entry.project.key
    case 'opening':
      return entry.path
    case 'pinned':
      return recentProjectId(entry.recent)
  }
}

/** The open project of a row with its worktrees. */
function checkouts(state: AppStore, entry: SidebarEntry): ProjectState[] {
  return entry.kind === 'open' ? [entry.project, ...worktreesOf(state, entry.project)] : []
}

function isPinned(recents: ReturnType<typeof RecentProjects.items>, root: string): boolean {
  return recents.find((recent) => recent.hostId === null && recent.path === root)?.pinned === true
}

/** One project row and the worktree rows nested under it. */
function ProjectWithWorktrees({ project, state, recentsPinned }: { project: ProjectState; state: AppStore; recentsPinned: boolean }) {
  const isSelected = state.selectedProjectId === project.id
  const hidden = hiddenWorktrees(state, project)
  const showsSpinner = (project.isRunning && !isSelected) || hidden.some((worktree) => worktree.isRunning)
  const unseenCount = project.unseenCount + hidden.reduce((sum, worktree) => sum + worktree.unseenCount, 0)
  return (
    <>
      <ProjectRow
        project={project}
        name={project.name}
        branch={project.branch && project.branch.length > 0 ? project.branch : null}
        isSelected={isSelected}
        isPinned={recentsPinned}
        hasWorktrees={worktreesOf(state, project).length > 0}
        isCollapsed={isCollapsed(project)}
        showsSpinner={showsSpinner}
        unseenCount={unseenCount}
      />
      {visibleWorktrees(state, project).map((worktree) => {
        const parent = parentProject(state, worktree)
        return (
          <div key={worktree.id} data-no-reorder="">
            <WorktreeRow
              project={worktree}
              label={worktree.worktreeLabel}
              branch={worktree.branch}
              root={worktree.root}
              isSelected={state.selectedProjectId === worktree.id}
              isRunning={worktree.isRunning}
              dirtyCount={worktree.dirtyCount}
              unseenCount={worktree.unseenCount}
              parentBranch={parent?.branch ?? parent?.name ?? 'parent'}
              canMerge={!worktree.isRunning && !(parent?.isRunning ?? false)}
            />
          </div>
        )
      })}
    </>
  )
}

// MARK: - Chats

/** The dot / spinner a chat row shows (SessionRow's `needsHelp`, `isRunning`, `unseen`). */
function sessionIndicator(chat: ChatState | null, isRunning: boolean): SessionIndicator {
  const unseen = chat?.unseen ?? null
  if (chat?.needsHelp) return { kind: 'help', label: helpLabel(chat, unseen) }
  if (isRunning) return { kind: 'running' }
  if (unseen) return { kind: 'unseen', tint: dotTint(unseen), label: dotLabel(unseen) }
  return null
}

/** Why the orange dot is up. */
function helpLabel(chat: ChatState, unseen: Unseen | null): string {
  if (chat.pendingQuestion !== null) return 'needs your answer'
  if (chat.pendingApproval !== null || unseen?.kind === 'approval') return 'approval waiting'
  return 'blocked, needs your help'
}

function dotTint(unseen: Unseen): 'accent' | 'danger' | 'warning' {
  switch (unseen.kind) {
    case 'finished':
      if (unseen.status === 'failed') return 'danger'
      if (unseen.status === 'blocked') return 'warning'
      return 'accent'
    case 'approval':
      return 'warning'
    case 'error':
      return 'danger'
  }
}

function dotLabel(unseen: Unseen): string {
  switch (unseen.kind) {
    case 'finished':
      return unseen.status === 'completed' ? 'finished, not opened yet' : `task ${unseen.status}, not opened yet`
    case 'approval':
      return 'approval waiting'
    case 'error':
      return 'error, not opened yet'
  }
}

function indicatorKey(indicator: SessionIndicator): string {
  if (indicator === null) return ''
  if (indicator.kind === 'running') return 'r'
  if (indicator.kind === 'help') return `h:${indicator.label}`
  return `u:${indicator.tint}:${indicator.label}`
}

/// The chat whose row is lit: also while its project's other tabs are up,
/// but not on Projects, Apps…
function shownSessionId(state: AppStore): string | null {
  return isProjectTab(state.sidebarItem) ? state.selectedSessionId : null
}

/// Everything the Chats section draws, as one string (see `projectsSignature`).
function chatsSignature(state: AppStore): string {
  const project = selectedProject(state)
  if (!project) return `none:${pendingProjectPaths(state).length > 0}`
  const parts = [project.id, state.selectedSessionId ?? '', shownSessionId(state) ?? '', `${project.sessionsLoading}`, project.sessionsError ?? '']
  for (const session of project.sessions) {
    const running = project.isRunningSession(session.id)
    parts.push(`${session.id}:${session.title}:${session.updated_at}:${running}:${indicatorKey(sessionIndicator(project.existingChat(session.id), running))}`)
  }
  return parts.join('|')
}

function ChatsSection() {
  const signature = useApp(chatsSignature)
  const order = usePref('chatOrder')
  const [headerHovering, setHeaderHovering] = useState(false)

  // `signature` stands for everything read from the store below.
  const content = useMemo(() => {
    const state = useApp.getState()
    const project = selectedProject(state)
    return { project, selectedSessionId: shownSessionId(state), openSessionId: state.selectedSessionId, pending: pendingProjectPaths(state).length > 0 }
  }, [signature])

  const showsAll = useApp((state) => content.project !== null && state.showsAllChats.has(content.project.id))
  const { project, selectedSessionId, openSessionId, pending } = content
  if (!project) {
    if (!pending) return null
    // The project about to be selected is still opening.
    return (
      <>
        <SidebarSectionHeader title="Chats" />
        <SessionRowsSkeleton />
      </>
    )
  }

  const sessions = arrange(project.sessions, order[project.key] ?? [], (session) => session.id, true)
  // The chat on show and the ones with a spinner or a dot never fold away.
  const fold = splitFold(sessions, CHAT_LIMIT, (session) => session.id === openSessionId || sessionIndicator(project.existingChat(session.id), project.isRunningSession(session.id)) !== null)
  const folded = !showsAll && fold.hidden.length > 0
  return (
    <>
      <SidebarSectionHeader
        title="Chats"
        onHoverChange={setHeaderHovering}
        trailing={
          // The button always holds its space so the header never changes
          // height; it fades in while the header is hovered (the spinner
          // takes its place otherwise).
          <span className={styles.chatsHeaderTrailing}>
            {!headerHovering && project.sessionsLoading && sessions.length > 0 ? (
              <span className={styles.headerSpinner}>
                <BrailleSpinner size={10} tint="var(--text-tertiary)" />
              </span>
            ) : null}
            <span className={[styles.headerButton, headerHovering ? styles.headerButtonShown : ''].filter(Boolean).join(' ')}>
              <IconButton icon="newChat" label="New chat" size={11} onClick={newChat} />
            </span>
          </span>
        }
      />
      {sessions.length === 0 ? (
        project.sessionsLoading ? (
          <SessionRowsSkeleton />
        ) : project.sessionsError !== null ? (
          <SessionsError error={project.sessionsError} project={project} />
        ) : (
          <div className={styles.noChats}>No chats yet</div>
        )
      ) : (
        <>
          <ReorderableRows
            key={project.id}
            rows={(folded ? fold.shown : sessions).map((session) => {
              const running = project.isRunningSession(session.id)
              return {
                id: session.id,
                height: ROW_HEIGHT,
                content: (
                  <SessionRow
                    session={session}
                    projectKey={project.key}
                    isSelected={selectedSessionId === session.id}
                    isRunning={running}
                    indicator={sessionIndicator(project.existingChat(session.id), running)}
                  />
                ),
              }
            })}
            lastTarget={folded ? CHAT_LIMIT - 1 : null}
            onMove={(id, index) => moveSidebarChat(sessions.map((session) => session.id), id, index, project.key)}
          />
          {fold.hidden.length > 0 ? (
            <ShowMoreRow hiddenCount={fold.hidden.length} isExpanded={showsAll} noun="chats" onToggle={() => useApp.getState().toggleAllChats(project.id)} />
          ) : null}
          {project.sessionsError !== null ? <SessionsError error={project.sessionsError} project={project} /> : null}
        </>
      )}
    </>
  )
}

/** The chat list could not be loaded: the error and a small Retry. */
function SessionsError({ error, project }: { error: string; project: ProjectState }) {
  return (
    <div className={styles.sessionsError}>
      <p className={`${styles.sessionsErrorText} selectable`}>{error}</p>
      <Button variant="bordered" size="small" className={styles.retry} onClick={() => void project.loadSessions()}>
        Retry
      </Button>
    </div>
  )
}

// MARK: - Account button

function accountTitle(gateway: GatewayStore): string {
  return gateway.name ?? (gateway.isSigningIn ? 'Signing in…' : 'Sign in')
}

function accountSubtitle(gateway: GatewayStore): string {
  if (gateway.isSignedIn) return `${gateway.balanceText ?? ''} credit`
  if (gateway.flow?.kind === 'waiting') return 'Approve in your browser'
  return gateway.isSigningIn ? 'Contacting ModelGateway…' : 'With ModelGateway'
}

/// `AccountButton`: the bottom-left "Sign in · With ModelGateway": opens the
/// profile page (Account and the settings tabs) on its last tab; signed out
/// and landing on Account, it also starts the device sign-in. Signed in it
/// shows the account's initial, name and balance. The "…" at its right goes
/// straight to one of the settings tabs.
function AccountButton() {
  const selected = useApp((state) => state.sidebarItem === 'account')
  const title = useGateway(accountTitle)
  const subtitle = useGateway(accountSubtitle)
  const signedIn = useGateway((state) => state.isSignedIn)
  const initial = useGateway((state) => state.initial)
  const signingIn = useGateway((state) => state.isSigningIn)
  return (
    <div className={[styles.account, selected ? styles.accountSelected : ''].filter(Boolean).join(' ')}>
      <Tooltip content={signedIn ? 'ModelGateway account, usage and settings' : 'Account and settings'}>
        <button type="button" className={styles.accountButton} aria-label={`${title}. ${subtitle}`} aria-current={selected ? 'page' : undefined} onClick={() => useGateway.getState().openAccount()}>
          {initial !== null ? (
            <span className={styles.avatar} aria-hidden="true">
              {initial}
            </span>
          ) : (
            <span className={styles.avatarIcon} aria-hidden="true">
              <Icon name="account" size={18} />
            </span>
          )}
          <span className={styles.accountText}>
            <span className={styles.accountTitle}>{title}</span>
            <span className={styles.accountSubtitle}>{subtitle}</span>
          </span>
          {signingIn ? <BrailleSpinner size={10} tint="var(--text-secondary)" /> : null}
        </button>
      </Tooltip>
      <MenuButton className={styles.accountMenu} items={accountMenu} placement="above" align="end" help="Account and settings" aria-label="Account and settings menu">
        <Icon name="more" size={13} />
      </MenuButton>
    </div>
  )
}

function accountMenu(): MenuItem[] {
  return [
    ...SETTINGS_TABS.map((tab): MenuItem => ({ label: settingsTabTitle(tab), onSelect: () => useApp.getState().openSettings(tab) })),
    { type: 'separator' },
    { label: 'Welcome screen', onSelect: selectWelcome },
  ]
}
