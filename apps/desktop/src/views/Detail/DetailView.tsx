import { lazy, Suspense, type ReactNode } from 'react'
import { EmptyPlaceholder } from '../../components/EmptyPlaceholder'
import { Skeleton } from '../../components/Skeleton'
import { getPref } from '../../models/preferences'
import { useApp, type AppStore, type SidebarItem } from '../../state/app'
import { pendingProjectPaths, selectedChat, selectedProject } from '../../state/selectors'
import type { IconName } from '../../theme/icons'
import { ChangesView } from '../Changes/ChangesView'
import { ChatView } from '../Chat/ChatView'
import { EmptyChatView } from '../Chat/EmptyChatView'
import { ProjectView } from '../Project/ProjectView'
import { ProjectsView } from '../Projects/ProjectsView'
import { ProfileView } from '../Settings/SettingsView'
import { WelcomeView } from '../Welcome/WelcomeView'
import styles from './DetailView.module.css'

// Apps loads on first use (views/preload.ts warms it once the app is up), so
// startup does not wait for it.
const AppsView = lazy(() => import('../Apps/AppsView').then((module) => ({ default: module.AppsView })))

/**
 * `DetailView` (Views/Detail/DetailView.swift): the centre pane under the
 * window-wide top bar: the screen for `sidebarItem` — Welcome, Projects,
 * Apps, the Chat tab, Changes, Project or the profile page (Account and the
 * settings tabs). Editor mode has panes of its own (`MainWindow`).
 */
export function DetailView() {
  const item = useApp((state) => state.sidebarItem)
  return (
    <div className={styles.detail}>
      <Suspense fallback={<div className={styles.loading} aria-busy="true" />}>{content(item)}</Suspense>
    </div>
  )
}

function content(item: SidebarItem): ReactNode {
  switch (item) {
    case 'welcome':
      return <WelcomeView />
    case 'projects':
      return <ProjectsView />
    case 'apps':
      return <AppsView />
    case 'chat':
      return <ChatTab />
    case 'changes':
      return <ChangesTab />
    case 'project':
      return <ProjectView />
    case 'editor':
      return null
    case 'account':
      return <ProfileView />
  }
}

/** What the Chat tab shows while no chat is open. */
type ChatTabState = 'loading' | 'emptySkeleton' | 'home'

/// The remembered chat being looked up (`restoringSessionId`), or the
/// project about to be selected still opening: the shape of what it will
/// land on. Otherwise the project's home screen, or "No project open".
function chatTabState(state: AppStore): ChatTabState {
  if (selectedProject(state)) return state.restoringSessionId !== null ? 'loading' : 'home'
  if (pendingProjectPaths(state).length > 0) return rememberedChatPending() ? 'loading' : 'emptySkeleton'
  return 'home'
}

/** The last selected project had a chat open when the app quit. */
function rememberedChatPending(): boolean {
  const id = getPref('lastSelectedProjectId')
  if (id === null) return false
  return getPref('lastSelectedSession')[id] !== undefined
}

function ChatTab() {
  const chat = useApp(selectedChat)
  const project = useApp(selectedProject)
  const state = useApp(chatTabState)
  if (chat) return <ChatView key={chat.sessionId} chat={chat} />
  if (state === 'loading') return <Skeleton.ChatLoading />
  if (state === 'emptySkeleton') return <Skeleton.EmptyChat />
  if (project) return <EmptyChatView key={project.id} project={project} />
  return <NoProject icon="folder" subtitle="Open a repository folder to start a chat." />
}

function ChangesTab() {
  const project = useApp(selectedProject)
  if (project) return <ChangesView key={project.id} project={project} />
  return <NoProject icon="changes" subtitle="Open a project to review and commit its changes." />
}

function NoProject({ icon, subtitle }: { icon: IconName; subtitle: string }) {
  return <EmptyPlaceholder icon={icon} title="No project open" subtitle={subtitle} actionTitle="Open a project…" onAction={() => void useApp.getState().chooseProject()} />
}
