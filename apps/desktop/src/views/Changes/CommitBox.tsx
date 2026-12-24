import { useEffect, useLayoutEffect, useRef, useState } from 'react'
import { gitStagedFiles, gitUnstagedFiles, type GitStatus } from '../../backend/types'
import { BareButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { MenuButton, type MenuItems } from '../../components/Menu'
import { formatShortcut } from '../../components/platform'
import { Tooltip } from '../../components/Tooltip'
import { useProjectValue } from '../../state/app'
import { commitFromBox, generateCommitMessage } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { Icon } from '../../theme/icons'
import type { ChangesDialogs } from './changesDialogs'
import { counted } from './changesStatus'
import { useWidthValue } from './measure'
import styles from './CommitBox.module.css'

const COMMIT_SHORTCUT = 'mod+Enter'
/** One line, growing to about six. */
const MESSAGE_MAX_HEIGHT = 108

/** `CommitBox`: the message with "Write it for me", and the commit button with the other ways to commit. */
export function CommitBox({ project, status, dialogs }: { project: ProjectState; status: GitStatus; dialogs: ChangesDialogs }) {
  const message = useProjectValue(project, (p) => p.commitMessage, '')
  const generating = useProjectValue(project, (p) => p.generatingMessage, false)
  const busy = useProjectValue(project, (p) => p.gitBusy !== null, false)
  const wantsFocus = useProjectValue(project, (p) => p.wantsCommitFocus, false)
  const fieldRef = useRef<HTMLTextAreaElement>(null)
  const buttonRef = useRef<HTMLDivElement>(null)
  const buttonWidth = useWidthValue(buttonRef, 295, (width) => width)

  useLayoutEffect(() => {
    const field = fieldRef.current
    if (!field) return
    field.style.height = 'auto'
    field.style.height = `${Math.min(MESSAGE_MAX_HEIGHT, field.scrollHeight)}px`
  }, [message, buttonWidth])

  useEffect(() => {
    if (!wantsFocus) return
    project.update((p) => (p.wantsCommitFocus = false))
    fieldRef.current?.focus()
  }, [project, wantsFocus])

  useEffect(
    () => () => {
      project.commitBoxFocused = false
    },
    [project],
  )

  const ticked = gitStagedFiles(status).length
  const total = status.files.length
  const isEmpty = message.trim().length === 0
  const canCommit = !isEmpty && !busy
  // With nothing ticked the button takes everything, and says so.
  const everything = total === 1 ? 'Commit 1 file' : `Commit all ${total} files`
  const count = ticked > 0 ? `Commit ${counted(ticked, 'file')}` : everything
  const title = count + (status.branch != null ? ` to ${status.branch}` : '')

  const items = (): MenuItems => [
    ticked > 0 && { label: `Commit ${counted(ticked, 'file')}`, icon: 'commitDot', shortcut: COMMIT_SHORTCUT, disabled: isEmpty, onSelect: () => void commitFromBox(project) },
    (ticked < total || gitUnstagedFiles(status).length > 0) && {
      label: everything,
      icon: 'commitDot',
      shortcut: ticked === 0 ? COMMIT_SHORTCUT : undefined,
      disabled: isEmpty,
      onSelect: () => void commitFromBox(project, { all: true }),
    },
    {
      label: 'Add to last commit',
      icon: 'stage',
      hint: 'Amend',
      disabled: status.head_subject == null || (ticked === 0 && isEmpty),
      onSelect: () => void commitFromBox(project, { amend: true }),
    },
    { type: 'separator' },
    { label: 'Undo last commit…', icon: 'undo', disabled: project.commitLog.length < 2, onSelect: dialogs.undoCommit },
  ]

  return (
    <div className={styles.box}>
      <div className={styles.message} onClick={() => fieldRef.current?.focus()}>
        <textarea
          ref={fieldRef}
          className={styles.field}
          rows={1}
          value={message}
          placeholder="Describe your changes"
          aria-label="Commit message"
          onChange={(event) => {
            const text = event.target.value
            project.update((p) => (p.commitMessage = text))
          }}
          onFocus={() => {
            project.commitBoxFocused = true
          }}
          onBlur={() => {
            project.commitBoxFocused = false
          }}
        />
        <Tooltip content={ticked > 0 ? 'Describe the ticked files with the project’s model' : 'Describe the changes with the project’s model'}>
          <BareButton
            className={styles.generate}
            disabled={generating}
            onClick={(event) => {
              event.stopPropagation()
              void generateCommitMessage(project)
            }}
          >
            {generating ? <BrailleSpinner size={11} tint="var(--text-secondary)" /> : <Icon name="generate" size={12} />}
            {generating ? 'Writing…' : 'Write it for me'}
          </BareButton>
        </Tooltip>
      </div>
      <div ref={buttonRef} className={[styles.commit, canCommit ? styles.enabled : ''].filter(Boolean).join(' ')}>
        <Tooltip content={canCommit ? `${title} (${formatShortcut(COMMIT_SHORTCUT)})` : 'Describe your changes first'}>
          <BareButton className={styles.main} disabled={!canCommit} onClick={() => void commitFromBox(project)}>
            <FittingText long={title} short={count} />
          </BareButton>
        </Tooltip>
        <MenuButton items={items} placement="above" align="end" minWidth={buttonWidth} help="More ways to commit" aria-label="More ways to commit" disabled={busy} className={styles.more}>
          <Icon name="chevronDown" size={10} />
        </MenuButton>
      </div>
    </div>
  )
}

/** `ViewThatFits`: without the branch where a long name leaves no room. */
function FittingText({ long, short }: { long: string; short: string }) {
  const ref = useRef<HTMLSpanElement>(null)
  const sizerRef = useRef<HTMLSpanElement>(null)
  const [fits, setFits] = useState(true)
  useLayoutEffect(() => {
    const element = ref.current
    if (!element) return
    const measure = () => setFits((sizerRef.current?.offsetWidth ?? 0) <= element.clientWidth)
    measure()
    const observer = new ResizeObserver(measure)
    observer.observe(element)
    return () => observer.disconnect()
  }, [long])
  return (
    <span ref={ref} className={styles.fitting}>
      <span ref={sizerRef} className={styles.sizer} aria-hidden>
        {long}
      </span>
      {fits ? long : short}
    </span>
  )
}
