// Port of apps/macos/ContextAgent/Views/Chat/UserMessageView.swift: the
// user's message as a white card at the right, with its images, attached
// files, footer and in-place editor.

import { convertFileSrc, invoke } from '@tauri-apps/api/core'
import { memo, useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent, type MouseEvent } from 'react'
import { AppButton, BareButton } from '../../components/AppButton'
import { ContextMenu } from '../../components/ContextMenu'
import type { MenuItems } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { formatShortcut, isModKey, revealLabel } from '../../components/platform'
import { Tooltip } from '../../components/Tooltip'
import { makeNoticeItem, outgoingPrompt, userTurnIsRewindable, utf8Length, type UserTurn } from '../../models/transcript'
import { useApp, useChatValue, type PathAction } from '../../state/app'
import type { ChatState } from '../../state/chat'
import { projectById, useCanRewind } from '../../state/selectors'
import { Icon, fileType } from '../../theme/icons'
import { useIsCompactChat } from './compactChat'
import { isAbsolutePath, messageAttachments, type MessageFile } from './messageAttachments'
import { SentPromptView } from './SentPromptView'
import { NoticeView, TranscriptHighlight, TranscriptTime } from './TranscriptItemViews'
import itemStyles from './TranscriptItemViews.module.css'
import styles from './UserMessageView.module.css'

export interface UserMessageViewProps {
  turn: UserTurn
  /** Find-in-chat query; matching runs are highlighted. */
  highlight?: string | null
  chat: ChatState
}

/**
 * `UserMessageView`: a white card like the input box, with the files sent
 * along as chips inside and images above it. The time and an Edit pencil
 * show under it on hover, context menu Copy / Resend / Edit message… / Undo
 * from this message…. A very long message is folded. While it is being
 * edited (`chat.editingTurnId`) the card is an editor. Runtime-injected
 * messages (`isRuntime`) render as a muted notice instead.
 */
export const UserMessageView = memo(function UserMessageView({ turn, highlight = null, chat }: UserMessageViewProps) {
  const editing = useChatValue(chat, (c) => c.editingTurnId === turn.id, false)
  const canRewind = useCanRewind(chat)
  const compact = useIsCompactChat()
  if (turn.isRuntime) return <RuntimeNotice turn={turn} highlight={highlight} />
  if (editing) return <UserMessageEditor chat={chat} />

  /// Editing needs the persisted message id and an idle project.
  const canEdit = canRewind && userTurnIsRewindable(turn)
  const clock = TranscriptTime.clock(turn.date)
  const beginEdit = () => useApp.getState().beginEdit(turn, chat)

  const menu = (): MenuItems => {
    const app = useApp.getState()
    return [
      { label: 'Copy', icon: 'copy', onSelect: () => app.copyToPasteboard(turn.text) },
      { label: 'Resend', icon: 'refresh', onSelect: () => void app.send(outgoingPrompt(turn.text, turn.images, turn.files)) },
      { type: 'separator' },
      { label: 'Edit message…', icon: 'edit', disabled: !canEdit, onSelect: beginEdit },
      { label: 'Undo from this message…', icon: 'undo', disabled: !canEdit, onSelect: () => app.undo(turn, chat) },
    ]
  }

  return (
    <div className={styles.message} role="group" aria-label={`You, ${clock}`}>
      {turn.sentPrompt ? (
        <div className={styles.sentPrompt}>
          <SentPromptView prompt={turn.sentPrompt} />
        </div>
      ) : null}
      <div className={[styles.column, compact ? styles.wide : ''].filter(Boolean).join(' ')}>
        {turn.images.length > 0 ? <UserImageStrip paths={turn.images} /> : null}
        <ContextMenu items={menu}>
          <MessageCard turn={turn} highlight={highlight} chat={chat} compact={compact} />
        </ContextMenu>
        <div className={styles.footer}>
          <span className={styles.clock}>{clock}</span>
          {canEdit ? (
            <Tooltip content="Edit this message and send it again (later messages are removed)">
              <BareButton className={styles.edit} aria-label="Edit message" onClick={beginEdit}>
                <Icon name="edit" size={10.5} />
              </BareButton>
            </Tooltip>
          ) : null}
        </div>
      </div>
    </div>
  )
})

function RuntimeNotice({ turn, highlight }: { turn: UserTurn; highlight: string | null }) {
  const item = useMemo(() => makeNoticeItem({ id: turn.id, lines: [turn.text], date: turn.date }), [turn.id, turn.text, turn.date])
  return <NoticeView item={item} highlight={highlight} />
}

// MARK: - Card

/** Lines a folded message shows; `.folded` clamps to it. */
const FOLDED_LINES = 12

/// Folding has to hide something worth a click: well past `FOLDED_LINES`.
/// Counted from the text; measuring it would lay a huge paste out twice.
function isLong(text: string, compact: boolean): boolean {
  if (!text.includes('\n') && utf8Length(text) <= 300) return false
  const columns = compact ? 44 : 60
  let lines = 0
  for (const line of text.split('\n')) {
    lines += Math.max(1, Math.ceil(utf8Length(line) / columns))
    if (lines > FOLDED_LINES + 5) return true
  }
  return false
}

function MessageCard({ turn, highlight, chat, compact }: { turn: UserTurn; highlight: string | null; chat: ChatState; compact: boolean }) {
  const [isUnfolded, setUnfolded] = useState(false)
  const message = useMemo(() => messageAttachments(turn), [turn])
  const folds = useMemo(() => isLong(message.text, compact), [message.text, compact]) && highlight === null
  return (
    <div className={styles.card}>
      {message.text.length > 0 ? (
        <div className={[styles.text, folds && !isUnfolded ? styles.folded : '', 'selectable'].filter(Boolean).join(' ')}>
          {TranscriptHighlight.render(message.text, highlight, itemStyles.hit)}
        </div>
      ) : null}
      {folds ? (
        <BareButton className={styles.fold} aria-expanded={isUnfolded} onClick={() => setUnfolded(!isUnfolded)}>
          {isUnfolded ? 'Show less' : 'Show more'}
        </BareButton>
      ) : null}
      {message.files.length > 0 ? (
        <div className={styles.files}>
          {message.files.map((file) => (
            <MessageFileChip key={file.path} file={file} chat={chat} />
          ))}
        </div>
      ) : null}
    </div>
  )
}

// MARK: - Editor

/** The card as an editor: Esc cancels, mod+Enter (or Send) asks keep-or-revert and re-sends. */
function UserMessageEditor({ chat }: { chat: ChatState }) {
  const text = useChatValue(chat, (c) => c.editingText, '')
  const compact = useIsCompactChat()
  const textareaRef = useRef<HTMLTextAreaElement>(null)

  useEffect(() => {
    const element = textareaRef.current
    if (!element) return
    element.focus()
    element.setSelectionRange(element.value.length, element.value.length)
  }, [])

  // The editor grows with its text between the CSS minimum and maximum.
  useLayoutEffect(() => {
    const element = textareaRef.current
    if (!element) return
    element.style.height = '0px'
    // `scrollHeight` leaves out the border.
    element.style.height = `${element.scrollHeight + element.offsetHeight - element.clientHeight}px`
  }, [text])

  const onKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    if (event.nativeEvent.isComposing) return
    if (event.key === 'Escape' && !event.shiftKey && !event.altKey && !isModKey(event)) {
      event.preventDefault()
      event.stopPropagation()
      useApp.getState().cancelEdit(chat)
    } else if (event.key === 'Enter' && isModKey(event)) {
      event.preventDefault()
      event.stopPropagation()
      useApp.getState().submitEdit(chat)
    }
  }

  return (
    <div className={[styles.editor, compact ? styles.wide : ''].filter(Boolean).join(' ')} role="group" aria-label="Editing your message">
      <textarea
        ref={textareaRef}
        className={styles.field}
        value={text}
        onChange={(event) => chat.setEditingText(event.target.value)}
        onKeyDown={onKeyDown}
        aria-label="Message"
        spellCheck
      />
      <div className={styles.editorFooter}>
        <span className={styles.hint}>Sending removes the reply and everything after it.</span>
        <AppButton height={28} onClick={() => useApp.getState().cancelEdit(chat)}>
          Cancel
        </AppButton>
        <Tooltip content={`Send the edited message (${formatShortcut('mod+Enter')})`}>
          <AppButton kind="primary" height={28} disabled={text.trim().length === 0} onClick={() => useApp.getState().submitEdit(chat)}>
            Send
          </AppButton>
        </Tooltip>
      </div>
    </div>
  )
}

// MARK: - Attached files

/** A file sent with a message; a click opens it in the editor (one from outside the project shows in the file manager). */
function MessageFileChip({ file, chat }: { file: MessageFile; chat: ChatState }) {
  const opensInEditor = !file.isDirectory && !isAbsolutePath(file.path)
  const perform = (action: PathAction) => {
    const state = useApp.getState()
    const project = projectById(state, chat.projectId)
    if (project) state.reveal(file.path, project, action)
  }
  const open = (event: MouseEvent) => {
    if (!opensInEditor) perform('revealInFileManager')
    else perform(isModKey(event) ? 'openWithEditor' : 'openInEditor')
  }
  const menu = (): MenuItems => [
    opensInEditor && { label: 'Open in Editor', icon: 'editor', onSelect: () => perform('openInEditor') },
    { label: revealLabel, icon: 'reveal', onSelect: () => perform('revealInFileManager') },
    { label: 'Copy path', icon: 'copy', onSelect: () => useApp.getState().copyToPasteboard(file.path) },
  ]
  return (
    <ContextMenu items={menu}>
      <Tooltip content={file.path}>
        <BareButton className={styles.chip} aria-label={`Attached ${file.isDirectory ? 'folder' : 'file'} ${file.name}`} onClick={open}>
          <Icon name={file.isDirectory ? 'folder' : fileType(file.path)} size={10.5} />
          <MiddleTruncate natural text={file.name} />
        </BareButton>
      </Tooltip>
    </ContextMenu>
  )
}

// MARK: - Images

/// The images sent with a message, as thumbnails above the card: click opens
/// one in the default viewer. A file deleted since (pasted images are pruned
/// after a month) shows a placeholder.
function UserImageStrip({ paths }: { paths: readonly string[] }) {
  return (
    <div className={styles.images}>
      {paths.map((path) => (
        <UserImageThumbnail key={path} path={path} />
      ))}
    </div>
  )
}

const THUMBNAIL_HEIGHT = 96

type ThumbnailState = { kind: 'loading' } | { kind: 'loaded'; src: string; width: number; height: number } | { kind: 'missing' }

function UserImageThumbnail({ path }: { path: string }) {
  const [state, setState] = useState<ThumbnailState>({ kind: 'loading' })

  useEffect(() => {
    let cancelled = false
    setState({ kind: 'loading' })
    let src: string
    try {
      src = convertFileSrc(path)
    } catch {
      setState({ kind: 'missing' })
      return
    }
    const image = new Image()
    image.onload = () => {
      if (cancelled) return
      const natural = { width: image.naturalWidth || 1, height: image.naturalHeight || 1 }
      const scale = Math.min((THUMBNAIL_HEIGHT * 2) / natural.width, THUMBNAIL_HEIGHT / natural.height)
      setState({ kind: 'loaded', src, width: natural.width * scale, height: natural.height * scale })
    }
    image.onerror = () => {
      if (!cancelled) setState({ kind: 'missing' })
    }
    image.src = src
    return () => {
      cancelled = true
    }
  }, [path])

  const name = path.split(/[\\/]/).pop() ?? path
  if (state.kind === 'loaded') {
    return (
      <Tooltip content={path}>
        <img
          src={state.src}
          alt={`Image ${name}`}
          className={styles.thumbnail}
          style={{ width: state.width, height: state.height }}
          draggable={false}
          onClick={() => {
            void invoke<void>('open_with_default_app', { path }).catch(() => undefined)
          }}
        />
      </Tooltip>
    )
  }
  const missing = state.kind === 'missing'
  return (
    <Tooltip content={missing ? 'The image is no longer available' : path}>
      <div className={styles.placeholder} role="img" aria-label={missing ? 'Image, no longer available' : `Image ${name}`}>
        {missing ? <Icon name="image" size={16} /> : null}
      </div>
    </Tooltip>
  )
}
