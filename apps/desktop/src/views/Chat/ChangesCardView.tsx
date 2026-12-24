// Port of apps/macos/ContextAgent/Views/Chat/ChangesCardView.swift.

import { useState, type MouseEvent } from 'react'
import { AppButton, BareButton } from '../../components/AppButton'
import { ContextMenu } from '../../components/ContextMenu'
import { LineCounts, spokenLineCounts } from '../../components/LineCounts'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { isModKey } from '../../components/platform'
import { Tooltip } from '../../components/Tooltip'
import type { LineChanges } from '../../models/toolMetadata'
import { userTurnIsRewindable } from '../../models/transcript'
import type { RunContext } from '../../models/transcriptLayout'
import { useApp, type PathAction } from '../../state/app'
import type { ChatState } from '../../state/chat'
import { isEditorMode, projectById, selectedProject, useCanRewind } from '../../state/selectors'
import { Icon, fileType } from '../../theme/icons'
import { QuietButton } from './QuietButton'
import { pathMenuItems } from './ToolTimelineView'
import styles from './ChangesCardView.module.css'

export interface ChangesCardViewProps {
  paths: readonly string[]
  run: RunContext | null
  chat: ChatState
}

const SHORT_LIST = 8

/**
 * `ChangesCardView`: the files a run changed: "3 files changed +64 −5" with
 * Undo and Review, then a row per file. Review opens the Changes page, a row
 * opens its file. Undo is the message's "Undo from this message…" with the
 * same question first (`RewindSheet`); it is there only for a run whose
 * message can be undone and whose files were saved beforehand.
 */
export function ChangesCardView({ paths, run, chat }: ChangesCardViewProps) {
  const [showsAll, setShowsAll] = useState(false)
  const canRewind = useCanRewind(chat)
  const files = paths.map((path) => ({ path, lines: run?.changes.get(path) ?? null }))
  // One more than the short list is no longer than "Show 1 more".
  const folds = files.length > SHORT_LIST + 1
  const prompt = run?.prompt ?? null
  const undoable = prompt !== null && userTurnIsRewindable(prompt) && prompt.hasSnapshot ? prompt : null
  const title = `${files.length} file${files.length === 1 ? '' : 's'} changed`

  const review = () => {
    const app = useApp.getState()
    if (isEditorMode(app)) app.setEditorPanel('changes')
    else app.setSidebarItem('changes')
  }

  const reveal = (path: string, action: PathAction) => {
    const app = useApp.getState()
    const project = projectById(app, chat.projectId) ?? selectedProject(app)
    if (project) app.reveal(path, project, action)
  }

  return (
    <div className={`chat-card ${styles.card}`} role="group" aria-label={title}>
      <div className={styles.header}>
        <span className={styles.title}>{title}</span>
        {/* A total only when every file's part of it is known. */}
        {files.every((file) => file.lines !== null) ? (
          <LineCounts added={files.reduce((sum, file) => sum + (file.lines?.added ?? 0), 0)} removed={files.reduce((sum, file) => sum + (file.lines?.removed ?? 0), 0)} />
        ) : null}
        <span className={styles.spacer} />
        {undoable ? (
          <Tooltip content="Take this turn back: you choose whether the files go back too">
            <QuietButton disabled={!canRewind} onClick={() => useApp.getState().undo(undoable, chat)}>
              Undo
            </QuietButton>
          </Tooltip>
        ) : null}
        <Tooltip content="Show the changes">
          <AppButton height={28} className={styles.review} onClick={review}>
            Review
          </AppButton>
        </Tooltip>
      </div>
      {(folds && !showsAll ? files.slice(0, SHORT_LIST) : files).map((file) => (
        <ChangedFileRow key={file.path} path={file.path} lines={file.lines} perform={(action) => reveal(file.path, action)} />
      ))}
      {folds ? (
        <BareButton className={`${styles.more} hairline-top`} onClick={() => setShowsAll(!showsAll)}>
          {showsAll ? 'Show fewer' : `Show ${files.length - SHORT_LIST} more`}
        </BareButton>
      ) : null}
    </div>
  )
}

/** Icon, name, folder, "+38 −4". Click opens the file in the editor, mod-click in the default editor. */
function ChangedFileRow({ path, lines, perform }: { path: string; lines: LineChanges | null; perform: (action: PathAction) => void }) {
  const cut = path.lastIndexOf('/')
  const label = `Changed file ${path}` + (lines ? ', ' + spokenLineCounts(lines.added, lines.removed) : '')
  return (
    <ContextMenu items={() => pathMenuItems(perform)}>
      <button type="button" className={`${styles.file} hairline-top`} aria-label={label} onClick={(event: MouseEvent) => perform(isModKey(event) ? 'openWithEditor' : 'openInEditor')}>
        <span className={styles.icon} aria-hidden="true">
          <Icon name={fileType(path)} size={11.5} />
        </span>
        <MiddleTruncate natural text={path.slice(cut + 1)} className={styles.name} />
        <span className={styles.folder}>
          <bdi>{cut > 0 ? path.slice(0, cut) : ''}</bdi>
        </span>
        {lines ? <LineCounts added={lines.added} removed={lines.removed} weight={400} className={styles.counts} /> : null}
      </button>
    </ContextMenu>
  )
}
