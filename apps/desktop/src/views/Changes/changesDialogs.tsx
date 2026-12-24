import { useMemo, useState, type ReactNode } from 'react'
import { gitFileCode, gitFileInIndex, gitFileIsConflicted, type GitFileStatus, type GitStatus } from '../../backend/types'
import { confirm } from '../../components/dialogs'
import type { MenuItem } from '../../components/Menu'
import { revealLabel } from '../../components/platform'
import type { PathAction } from '../../markdown/fileReferences'
import { useApp } from '../../state/app'
import { ChatState } from '../../state/chat'
import { discardChanges, setIncluded, undoLastCommit } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { counted, lastPathComponent } from './changesStatus'
import { CommitFileSheet, PushSheet } from './GitSheets'

/** `ChangesDialogs`: the windows and confirmations the list and the page open. */
export interface ChangesDialogs {
  push: () => void
  commitFile: (file: GitFileStatus) => void
  discard: (files: readonly GitFileStatus[], staged: boolean) => void
  undoCommit: () => void
}

/** What opens the dialogs, and the sheets to mount. */
export function useChangesDialogs(project: ProjectState): [ChangesDialogs, ReactNode] {
  const [sheet, setSheet] = useState<'push' | 'file' | null>(null)
  const [file, setFile] = useState<GitFileStatus | null>(null)
  const dialogs = useMemo<ChangesDialogs>(
    () => ({
      push: () => setSheet('push'),
      commitFile: (target) => {
        setFile(target)
        setSheet('file')
      },
      discard: (files, staged) =>
        void (async () => {
          const ok = await confirm({
            title: files.length === 1 && files[0] ? `Discard your changes to ${lastPathComponent(files[0].path)}?` : `Discard your changes to ${files.length} files?`,
            message: discardMessage(files, staged),
            confirmLabel: 'Discard changes',
            destructive: true,
          })
          if (ok) await discardChanges(files, staged, project)
        })(),
      undoCommit: () =>
        void (async () => {
          const status = project.gitStatus
          if (!status) return
          if (await confirm({ title: 'Undo the last commit?', message: undoMessage(status), confirmLabel: 'Undo commit' })) await undoLastCommit(project)
        })(),
    }),
    [project],
  )
  const close = () => setSheet(null)
  return [
    dialogs,
    <>
      <PushSheet project={project} open={sheet === 'push'} onClose={close} />
      {file ? <CommitFileSheet project={project} file={file} open={sheet === 'file'} onClose={close} /> : null}
    </>,
  ]
}

function discardMessage(files: readonly GitFileStatus[], staged: boolean): string {
  // `A` is new too, unless only what was edited after ticking it goes.
  const fresh = files.filter((file) => gitFileCode(file) === '?' || (staged && gitFileCode(file) === 'A')).length
  const kept = !staged && files.some(gitFileInIndex)
  const total = files.length
  const back = kept ? 'the version that is ready to commit' : 'your last commit'
  const parts: string[] = []
  if (fresh === total) {
    parts.push(total === 1 ? 'It is a new file, so it will be deleted.' : 'They are new files, so they will be deleted.')
  } else {
    parts.push(total === 1 ? `The file goes back to ${back}.` : `The files go back to ${back}.`)
    if (fresh > 0) parts.push(`${counted(fresh, 'new file')} ${fresh === 1 ? 'is' : 'are'} deleted.`)
  }
  parts.push('You can’t undo this.')
  return parts.join(' ')
}

function undoMessage(status: GitStatus): string {
  const subject = ChatState.clip(status.head_subject ?? '', 60)
  const pushed = status.upstream != null && (status.ahead ?? 0) === 0
  return (
    `“${subject}” is removed from ${status.branch ?? 'the branch'}. Its changes stay, ready to commit again.` +
    (pushed ? ` It is already on ${status.upstream ?? 'the remote'} and stays there.` : '')
  )
}

/** `fileMenu`: a file's actions: "…" on its card, right click in the list. */
export function fileMenuItems(file: GitFileStatus, staged: boolean, project: ProjectState, dialogs: ChangesDialogs): MenuItem[] {
  const disabled = gitFileIsConflicted(file) || project.gitBusy !== null
  const open = (action: PathAction) => () => useApp.getState().reveal(file.path, project, action)
  return [
    staged
      ? { label: 'Leave out', icon: 'unstage', onSelect: () => setIncluded(false, [file], project) }
      : { label: 'Include', icon: 'stage', onSelect: () => setIncluded(true, [file], project) },
    { label: 'Commit only this file…', icon: 'commitDot', disabled, onSelect: () => dialogs.commitFile(file) },
    { type: 'separator' },
    { label: 'Open in Editor', icon: 'editor', onSelect: open('openInEditor') },
    { label: 'Open in default app', icon: 'openFull', onSelect: open('openWithEditor') },
    { label: revealLabel, icon: 'reveal', onSelect: open('revealInFileManager') },
    { label: 'Copy path', icon: 'copy', onSelect: open('copyPath') },
    { type: 'separator' },
    { label: 'Discard changes…', icon: 'discard', destructive: true, disabled, onSelect: () => dialogs.discard([file], staged) },
  ]
}
