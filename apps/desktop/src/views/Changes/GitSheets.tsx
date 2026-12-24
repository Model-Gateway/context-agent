import { useId, useRef, useState, type ReactNode } from 'react'
import { errorText } from '../../backend/errors'
import { gitFileCode, type GitFileStatus, type GitStatus } from '../../backend/types'
import { AppButton, BareButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { CheckBox } from '../../components/CheckBox'
import { CopyButton } from '../../components/CopyButton'
import { LineCounts } from '../../components/LineCounts'
import { MenuPicker } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { Sheet } from '../../components/Sheet'
import { toasts } from '../../components/toasts'
import { useProjectValue } from '../../state/app'
import { checkout, commit, pull, push } from '../../state/git'
import type { ProjectState } from '../../state/project'
import { fileType, Icon } from '../../theme/icons'
import { counted, lastPathComponent } from './changesStatus'
import styles from './GitSheets.module.css'

// Port of apps/macos/ContextAgent/Views/Changes/GitSheets.swift: the Changes
// page's windows: push, a new branch, and committing one file.

const SHEET_WIDTH = 400

interface GitSheetProps {
  project: ProjectState
  open: boolean
  onClose: () => void
}

/** Changes each time the sheet opens: as a `key` it starts the sheet's state afresh, and leaves it alone while it closes. */
function useOpening(open: boolean): number {
  const [state, setState] = useState({ open, count: 0 })
  if (state.open !== open) setState({ open, count: open ? state.count + 1 : state.count })
  return state.count
}

/** `GitWell`: a quiet box: the commits, the remote, git's words. */
function Well({ children }: { children: ReactNode }) {
  return <div className={styles.well}>{children}</div>
}

// MARK: - Push

interface Failure {
  /** `behind`: the remote branch has commits this one lacks. `stale`: overwrite refused, someone pushed since the last fetch. */
  reason: 'behind' | 'stale' | 'other'
  output: string
}

function pushFailure(message: string): Failure {
  return {
    output: message.replaceAll('git push failed: ', ''),
    reason: message.includes('stale info') ? 'stale' : message.includes('fetch first') || message.includes('non-fast-forward') ? 'behind' : 'other',
  }
}

/** `origin/feature/x` split at the remote's name. */
function upstreamTarget(status: GitStatus | null): { remote: string; branch: string } | null {
  const upstream = status?.upstream
  if (upstream == null) return null
  const names = (status?.remotes ?? []).map((remote) => remote.name).sort((a, b) => b.length - a.length)
  const remote = names.find((name) => upstream.startsWith(`${name}/`))
  return remote === undefined ? null : { remote, branch: upstream.slice(remote.length + 1) }
}

/** `https://user@github.com/acme/app.git` → `github.com/acme/app`. */
function remoteAddress(url: string): string {
  let text = url
  const scheme = text.indexOf('://')
  if (scheme >= 0) {
    text = text.slice(scheme + 3)
    const at = text.indexOf('@')
    const slash = text.indexOf('/')
    if (at >= 0 && (slash < 0 || at < slash)) text = text.slice(at + 1)
  } else if (text.startsWith('git@')) {
    text = text.slice(4).replaceAll(':', '/')
  }
  return text.endsWith('.git') ? text.slice(0, -4) : text
}

/// `PushSheet`: the commits about to go and one button. The remote, the
/// branch and the rarer settings are under "Options". A push that is behind
/// the remote offers Pull; a branch without an upstream is published.
export function PushSheet(props: GitSheetProps) {
  return <PushWindow key={useOpening(props.open)} {...props} />
}

function PushWindow({ project, open, onClose }: GitSheetProps) {
  const status = useProjectValue(project, (p) => p.gitStatus, null)
  const unpushed = useProjectValue(project, (p) => p.unpushedCommits, [])
  const remotes = status?.remotes ?? []

  const [remote, setRemote] = useState(() => upstreamTarget(status)?.remote ?? remotes[0]?.name ?? '')
  const [branchText, setBranchText] = useState(() => upstreamTarget(status)?.branch ?? status?.branch ?? '')
  const [remember, setRemember] = useState(() => upstreamTarget(status) === null)
  const [overwrite, setOverwrite] = useState(false)
  const [showsOptions, setShowsOptions] = useState(false)
  const [failure, setFailure] = useState<Failure | null>(null)
  const [working, setWorking] = useState<string | null>(null)

  const local = status?.branch ?? 'HEAD'
  const branch = branchText.trim()
  const target = `${remote}/${branch}`
  const targetsUpstream = target === status?.upstream
  const isPublishing = status?.upstream == null
  const ahead = status?.ahead ?? 0
  /** The upstream has everything already. */
  const nothingToPush = targetsUpstream && ahead === 0 && !overwrite
  const canPush = working === null && !nothingToPush && remote.length > 0 && branch.length > 0 && status?.branch != null

  const title = (() => {
    if (remotes.length === 0) return 'No remote to push to'
    if (failure) return `Couldn’t push to ${target}`
    if (isPublishing) return `Publish ${local}`
    if (!targetsUpstream) return `Push to ${target}`
    if (ahead === 0) return overwrite ? `Overwrite ${target}` : 'Nothing to push'
    return `Push ${counted(ahead, 'commit')}`
  })()

  const subtitle = (() => {
    if (remotes.length === 0) {
      return `${project.name} isn’t connected to a remote yet. Run this in the Terminal with your repository’s address, then check again.`
    }
    switch (failure?.reason) {
      case 'behind':
        return 'Someone pushed commits you don’t have yet.' + (targetsUpstream ? ' Pull them first, then push again.' : ` Get them into ${local} first, then push again.`)
      case 'stale':
        return 'Someone pushed since your last refresh, so nothing was overwritten. Refresh and look at their commits first.'
      case 'other':
        return 'Git said:'
    }
    if (isPublishing) return `This branch isn’t on a remote yet. Publishing adds it to ${remote}.`
    if (nothingToPush) return `${target} already has all your commits.`
    return `From ${local} to ${target}`
  })()

  const run = (label: string, body: () => Promise<void>) => {
    setWorking(label)
    void body().finally(() => setWorking(null))
  }

  const main = (() => {
    if (remotes.length === 0) {
      return { label: 'Check again', enabled: working === null, act: () => run('Checking', () => project.refreshGit()) }
    }
    if (failure?.reason === 'behind' && targetsUpstream && !overwrite) {
      return {
        label: 'Pull',
        enabled: working === null,
        act: () =>
          run('Pulling', async () => {
            if (await pull(false, project)) setFailure(null)
          }),
      }
    }
    return {
      label: overwrite ? 'Overwrite and push' : isPublishing ? 'Publish branch' : 'Push',
      enabled: canPush,
      act: () => {
        setFailure(null)
        run('Pushing', async () => {
          try {
            // `local:remote` when the two names differ.
            const text = await push(project, { remote, branch: branch === local ? branch : `${local}:${branch}`, setUpstream: remember, force: overwrite })
            toasts.push({ message: `Pushed ${local} to ${target}.`, level: 'success', details: text.length === 0 ? undefined : text })
            onClose()
          } catch (error) {
            setFailure(pushFailure(errorText(error)))
          }
        })
      },
    }
  })()

  const entry = remotes.find((candidate) => candidate.name === remote)
  let summary: ReactNode = null
  if (remotes.length === 0) {
    summary = (
      <Well>
        <div className={styles.command}>
          <code className="selectable">{'git remote add origin <address>'}</code>
          <CopyButton text="git remote add origin " label="Copy command" />
        </div>
      </Well>
    )
  } else if (failure) {
    summary = (
      <Well>
        <pre className={`${styles.output} selectable`}>{failure.output.replaceAll('\t', ' ')}</pre>
      </Well>
    )
  } else if (targetsUpstream) {
    const commits = unpushed.slice(0, Math.min(ahead, 4))
    summary = commits.length > 0 && (
      <Well>
        {/* The newest four, then how many more. */}
        <div className={styles.commits}>
          {commits.map((commit) => (
            <div key={commit.hash} className={styles.commit}>
              <Icon name="commitDot" size={10} />
              <span className={styles.subject}>{commit.subject}</span>
              <span className={styles.hash}>{commit.short}</span>
            </div>
          ))}
          {ahead > 4 ? <span className={styles.quiet}>{`and ${ahead - 4} more`}</span> : null}
        </div>
      </Well>
    )
  } else if (entry && !showsOptions) {
    summary = (
      <Well>
        <div className={styles.remote}>
          <Icon name="browser" size={13} />
          <span className={styles.remoteName}>{entry.name}</span>
          <MiddleTruncate text={remoteAddress(entry.url)} className={styles.remoteAddress} />
        </div>
      </Well>
    )
  }
  const showsSettings = remotes.length > 0 && showsOptions

  return (
    <Sheet
      open={open}
      onClose={onClose}
      onReturn={() => main.enabled && main.act()}
      width={SHEET_WIDTH}
      title={title}
      subtitle={subtitle}
      initialFocus="sheet"
      footer={
        <>
          {remotes.length > 0 ? (
            <BareButton className={styles.optionsToggle} aria-expanded={showsOptions} onClick={() => setShowsOptions(!showsOptions)}>
              <Icon name="chevronRight" size={9} className={showsOptions ? styles.turned : undefined} />
              Options
            </BareButton>
          ) : null}
          {working !== null ? (
            <span role="img" aria-label={working}>
              <BrailleSpinner size={13} tint="var(--text-secondary)" />
            </span>
          ) : null}
          <AppButton onClick={onClose}>Cancel</AppButton>
          <AppButton kind={overwrite && main.label !== 'Check again' ? 'destructive' : 'primary'} disabled={!main.enabled} onClick={main.act}>
            {main.label}
          </AppButton>
        </>
      }
    >
      {summary || showsSettings ? (
        <div className={styles.content}>
          {summary}
          {showsSettings ? (
            <fieldset className={styles.options} disabled={working !== null}>
              <div className={styles.grid}>
                <span>Remote</span>
                <MenuPicker
                  label="Remote"
                  value={remote}
                  options={remotes.map((candidate) => ({ value: candidate.name, label: `${candidate.name}\u00a0 ${remoteAddress(candidate.url)}` }))}
                  onChange={(name) => {
                    setRemote(name)
                    setFailure(null)
                  }}
                />
                <span>Branch</span>
                <input
                  className={styles.field}
                  value={branchText}
                  placeholder="Branch"
                  aria-label="Branch"
                  spellCheck={false}
                  onChange={(event) => {
                    setBranchText(event.target.value)
                    setFailure(null)
                  }}
                />
              </div>
              <div className={styles.checks}>
                <Option title={`Remember this remote for ${local}`} detail="Pull and Push use it from now on" checked={remember} onChange={setRemember} />
                <Option
                  title={`Overwrite ${target}`}
                  detail={overwrite ? 'Replaces the commits there, unless someone pushed since your last refresh.' : undefined}
                  warns
                  checked={overwrite}
                  onChange={(on) => {
                    setOverwrite(on)
                    setFailure(null)
                  }}
                />
              </div>
            </fieldset>
          ) : null}
        </div>
      ) : null}
    </Sheet>
  )
}

function Option({ title, detail, warns = false, checked, onChange }: { title: string; detail?: string; warns?: boolean; checked: boolean; onChange: (checked: boolean) => void }) {
  return (
    <div className={styles.option} onClick={() => onChange(!checked)}>
      <CheckBox checked={checked} onChange={onChange} label={title} />
      <div>
        <div className={styles.optionTitle}>{title}</div>
        {detail ? <div className={warns ? styles.warning : styles.quiet}>{detail}</div> : null}
      </div>
    </div>
  )
}

// MARK: - New branch

/** `NewBranchSheet`: a name; the branch starts at the current commit and is switched to. */
export function NewBranchSheet(props: GitSheetProps) {
  return <NewBranchWindow key={useOpening(props.open)} {...props} />
}

function NewBranchWindow({ project, open, onClose }: GitSheetProps) {
  const current = useProjectValue(project, (p) => p.gitStatus?.branch ?? null, null)
  const [name, setName] = useState('')
  const fieldRef = useRef<HTMLInputElement>(null)
  const branch = name.trim()

  const create = () => {
    if (branch.length === 0) return
    onClose()
    void checkout(branch, true, project)
  }

  return (
    <Sheet
      open={open}
      onClose={onClose}
      onReturn={create}
      width={SHEET_WIDTH}
      title="New branch"
      subtitle={`Starts from your latest commit${current !== null ? ` on ${current}` : ''}. Uncommitted changes come with you.`}
      initialFocus={fieldRef}
      footer={
        <>
          <AppButton onClick={onClose}>Cancel</AppButton>
          <AppButton kind="primary" disabled={branch.length === 0} onClick={create}>
            Create and switch
          </AppButton>
        </>
      }
    >
      <input
        ref={fieldRef}
        className={`${styles.field} ${styles.tall}`}
        value={name}
        placeholder="Branch name"
        aria-label="Branch name"
        spellCheck={false}
        autoComplete="off"
        onChange={(event) => setName(event.target.value)}
      />
    </Sheet>
  )
}

// MARK: - Commit one file

export interface CommitFileSheetProps extends GitSheetProps {
  file: GitFileStatus
}

/** `CommitFileSheet`: commits one file, whatever else is ticked, with a message that starts from its name. */
export function CommitFileSheet(props: CommitFileSheetProps) {
  return <CommitFileWindow key={useOpening(props.open)} {...props} />
}

function defaultMessage(file: GitFileStatus): string {
  const verbs: Record<string, string> = { A: 'Add', '?': 'Add', D: 'Remove', R: 'Rename' }
  return `${verbs[gitFileCode(file)] ?? 'Update'} ${lastPathComponent(file.path)}`
}

function CommitFileWindow({ project, file, open, onClose }: CommitFileSheetProps) {
  const branch = useProjectValue(project, (p) => p.gitStatus?.branch ?? null, null)
  const [message, setMessage] = useState(() => defaultMessage(file))
  const [committing, setCommitting] = useState(false)
  const fieldRef = useRef<HTMLTextAreaElement>(null)
  const pathId = useId()
  const name = lastPathComponent(file.path)
  const text = message.trim()

  const run = async () => {
    setCommitting(true)
    const done = await commit(text, project, { paths: [file.path] })
    setCommitting(false)
    if (done !== null) onClose()
  }

  return (
    <Sheet
      open={open}
      onClose={onClose}
      width={SHEET_WIDTH}
      title={`Commit only ${name}`}
      subtitle="Your other changes stay as they are."
      initialFocus={fieldRef}
      footer={
        <>
          {committing ? <BrailleSpinner size={13} tint="var(--text-secondary)" /> : null}
          <AppButton onClick={onClose}>Cancel</AppButton>
          <AppButton kind="primary" disabled={committing || text.length === 0} onClick={() => void run()}>
            {`Commit 1 file${branch !== null ? ` to ${branch}` : ''}`}
          </AppButton>
        </>
      }
    >
      <div className={styles.fileContent}>
        <Well>
          <div className={styles.file}>
            <Icon name={fileType(file.path)} size={13} />
            <span id={pathId} className={styles.path}>
              <bdi>
                {file.path.slice(0, file.path.lastIndexOf(name))}
                <span className={styles.pathName}>{name}</span>
              </bdi>
            </span>
            <LineCounts added={file.insertions} removed={file.deletions} />
          </div>
        </Well>
        <textarea ref={fieldRef} className={styles.message} value={message} aria-label="Commit message" aria-describedby={pathId} onChange={(event) => setMessage(event.target.value)} />
      </div>
    </Sheet>
  )
}
