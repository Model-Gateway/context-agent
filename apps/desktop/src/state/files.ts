import { invoke } from '@tauri-apps/api/core'
import { errorText } from '../backend/errors'
import { confirm } from '../components/dialogs'
import { isMac } from '../components/platform'
import { toasts } from '../components/toasts'
import { useApp } from './app'
import { documentsDeleted, documentsMoved, openInEditor } from './editor'
import { FileTreeModel, type FileNode, type ProjectState } from './project'

// The Files tab's operations (`extension AppState` "Operations" in
// Views/Inspector/FilesTab.swift): New File · New Folder · Rename ·
// Duplicate · Delete, through `file/create`, `file/move`, `file/copy` and
// `file/delete` on the project's backend, so they work on a remote host too.
// A local entry is deleted into the Recycle Bin / Trash (`fs_move_to_trash`).

/** What the context menu does to an entry besides the path actions (`FileOperation`). */
export type FileOperation = 'newFile' | 'newFolder' | 'rename' | 'duplicate' | 'delete'

function failed(what: string, error: unknown): void {
  const text = errorText(error)
  toasts.push({ message: `${what}: ${text}`, level: 'error', details: text })
}

function lastComponent(path: string): string {
  const slash = path.lastIndexOf('/')
  return slash < 0 ? path : path.slice(slash + 1)
}

/// `createEntry(named:in:isDirectory:project:)`: `file/create` of `name`
/// (which may hold `/` for folders on the way) in `parent`; a new file opens
/// in the Editor.
export async function createEntry(typed: string, parent: string, isDirectory: boolean, project: ProjectState): Promise<void> {
  const name = typed.replace(/\\/g, '/').replace(/^\/+|\/+$/g, '')
  if (name.length === 0) return
  try {
    const entry = await project.backend.fileCreate(project.id, parent.length === 0 ? name : `${parent}/${name}`, isDirectory)
    await project.fileTree.reveal(entry.path)
    if (!entry.is_dir) openInEditor(entry.path, project)
    useApp.getState().scheduleGitRefresh(project)
  } catch (error) {
    failed(`Could not create ${name}`, error)
  }
}

/** `renameEntry(at:to:in:)`: `file/move` within the entry's folder; open documents follow. */
export async function renameEntry(path: string, name: string, project: ProjectState): Promise<void> {
  const parent = FileTreeModel.parent(path)
  const oldName = lastComponent(path)
  if (name === oldName) return
  if (/[\\/]/.test(name)) {
    toasts.push({
      message: 'A name cannot contain “/” or “\\”.',
      level: 'error',
    })
    return
  }
  try {
    const entry = await project.backend.fileMove(project.id, path, parent.length === 0 ? name : `${parent}/${name}`)
    documentsMoved(path, entry.path, project)
    await project.fileTree.entryMoved(path, entry.path)
    useApp.getState().scheduleGitRefresh(project)
  } catch (error) {
    failed(`Could not rename ${oldName}`, error)
  }
}

/** `duplicateEntry(_:in:)`: `file/copy` to "name copy" beside the original. */
export async function duplicateEntry(node: FileNode, project: ProjectState): Promise<void> {
  try {
    const entry = await project.backend.fileCopy(project.id, node.path)
    await project.fileTree.reveal(entry.path)
    useApp.getState().scheduleGitRefresh(project)
  } catch (error) {
    failed(`Could not duplicate ${node.name}`, error)
  }
}

/** Where a deleted local entry goes, as the platform calls it. */
export const trashName = isMac ? 'Trash' : 'Recycle Bin'

/// `deleteEntry(_:in:)`: asks, then moves a local entry to the Recycle Bin /
/// Trash; on a remote host there is none, so `file/delete` removes it for good.
export async function deleteEntry(node: FileNode, project: ProjectState): Promise<void> {
  const what = node.isDirectory ? 'The folder and everything in it' : 'The file'
  const confirmed = project.isRemote
    ? await confirm({
        title: `Delete “${node.name}”?`,
        message: `${what} ${node.isDirectory ? 'are' : 'is'} deleted from ${project.hostLabel ?? 'the remote host'} for good. This cannot be undone.`,
        confirmLabel: 'Delete',
        destructive: true,
      })
    : await confirm({
        title: `Move “${node.name}” to the ${trashName}?`,
        message: `${what} can be put back from the ${trashName}.`,
        confirmLabel: `Move to ${trashName}`,
        destructive: true,
      })
  if (!confirmed) return
  try {
    if (project.isRemote) await project.backend.fileDelete(project.id, node.path)
    else
      await invoke<void>('fs_move_to_trash', {
        path: project.fileTree.absolutePath(node.path),
      })
    documentsDeleted(node.path, project)
    if (project.fileTree.selectedPath === node.path) project.fileTree.select(null)
    await project.fileTree.reload()
    useApp.getState().scheduleGitRefresh(project)
  } catch (error) {
    failed(`Could not delete ${node.name}`, error)
  }
}
