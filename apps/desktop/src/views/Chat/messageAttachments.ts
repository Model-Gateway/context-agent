// Port of `MessageAttachments` in apps/macos/ContextAgent/Views/Chat/ChatCard.swift.

import { isPastedPath, pathName } from '../../models/attachments'
import type { UserTurn } from '../../models/transcript'

export interface MessageFile {
  path: string
  name: string
  isDirectory: boolean
}

export interface MessageAttachments {
  /** The message without the list of its files. */
  text: string
  files: MessageFile[]
}

const MARKER = 'Attached files:\n'

export function isAbsolutePath(path: string): boolean {
  return path.startsWith('/') || path.startsWith('\\\\') || /^[A-Za-z]:[\\/]/.test(path)
}

/// The files a message was sent with. The composer appends them to the text
/// as a list for the model (`attachmentPrompt`); the card shows them as
/// chips instead.
export function messageAttachments(turn: UserTurn): MessageAttachments {
  let text = turn.text
  let files: MessageFile[] = []
  const at = text.lastIndexOf(MARKER)
  if (at === 0 || (at > 0 && text.slice(0, at).endsWith('\n\n'))) {
    const lines = text.slice(at + MARKER.length).split('\n')
    if (lines.every((line) => line.startsWith('- ') && line.length > 2)) {
      files = lines.map((line) => {
        const entry = line.slice(2)
        const isDirectory = entry.endsWith('/')
        const path = (isDirectory ? entry.slice(0, -1) : entry).replace(/^"+|"+$/g, '')
        return { path, name: isAbsolutePath(path) ? pathName(path) : path, isDirectory }
      })
      text = text.slice(0, at).replace(/^\n+|\n+$/g, '')
    }
  }
  // Pasted documents travel as content only.
  for (const file of turn.files) {
    const sent = file.path.replaceAll('\\', '/')
    const listed = files.some((known) => {
      const path = known.path.replaceAll('\\', '/')
      return sent === path || sent.endsWith('/' + path)
    })
    if (!listed) files.push({ path: file.path, name: isPastedPath(file.path) ? 'Pasted document' : file.name, isDirectory: false })
  }
  return { text, files }
}
