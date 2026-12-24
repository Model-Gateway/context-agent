import { useEffect, useRef } from 'react'
import { describe, type BackendFailure } from '../../backend/errors'
import type { InitializeResult } from '../../backend/types'
import { AppButton } from '../../components/AppButton'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { Sheet } from '../../components/Sheet'
import { toasts } from '../../components/toasts'
import type { LogLine } from '../../models/reducer'
import { abbreviatedPath } from '../../models/recentProject'
import { hostDisplayName, type SSHHost } from '../../models/sshHost'
import { SETTINGS_TAB_REMOTE_HOSTS, approvalModeLabel, backend, remoteConnection, useApp, useProjectValue } from '../../state/app'
import type { RemoteConnection } from '../../state/remote'
import { projectsOn, selectedProject, useConnectionLabel } from '../../state/selectors'
import { useUpdater } from '../../state/updater'
import { Icon } from '../../theme/icons'
import { InspectorMenu, InspectorNote, InspectorRow, InspectorSection } from './InspectorSection'
import { MiddleText } from './MiddleText'
import { cx } from './inspectorShared'
import styles from './BackendSection.module.css'

type BackendCondition =
  | { kind: 'ready' }
  | { kind: 'starting' }
  | { kind: 'disconnected' }
  | { kind: 'failed'; failure: BackendFailure }
  /** Connected, but the host's ctx is older than the app's. */
  | { kind: 'outdated'; version: string }

/** The `ctx` process the selected project runs on: the local one, or the one on the project's SSH host. */
interface BackendStatus {
  condition: BackendCondition
  host: SSHHost | null
  remote: RemoteConnection | null
  config: InitializeResult | null
  /** "ctx 0.1.8 · connected" */
  label: string
}

function useBackendStatus(): BackendStatus {
  const host = useApp((state) => selectedProject(state)?.host ?? null)
  useApp(() => remoteConnection(host?.id)?.version ?? -1)
  const connection = useApp((state) => state.connection)
  const localConfig = useApp((state) => state.config)
  const localLabel = useConnectionLabel()
  if (host === null) {
    return { condition: connection.kind === 'connecting' ? { kind: 'starting' } : connection.kind === 'failed' ? connection : { kind: 'ready' }, host, remote: null, config: localConfig, label: localLabel }
  }
  const remote = remoteConnection(host.id)
  return { condition: remoteCondition(remote), host, remote, config: remote?.client.initializeResult ?? null, label: remote?.label ?? 'Disconnected' }
}

function remoteCondition(remote: RemoteConnection | null): BackendCondition {
  switch (remote?.state.kind) {
    case 'connecting':
      return { kind: 'starting' }
    case 'failed':
      return { kind: 'failed', failure: remote.state.failure }
    case 'ready':
      return remote.isOutdated ? { kind: 'outdated', version: remote.state.result.ctx_version } : { kind: 'ready' }
    default:
      return { kind: 'disconnected' }
  }
}

function openBackendSettings(host: SSHHost | null): void {
  useApp.getState().openSettings(host === null ? undefined : SETTINGS_TAB_REMOTE_HOSTS)
}

/**
 * Says so at the top of the Run tab when the backend is not healthy, with
 * what helps; nothing at all while it is (`BackendSection`).
 */
export function BackendSection({ showDetails }: { showDetails: () => void }) {
  const status = useBackendStatus()
  const appVersion = useUpdater((state) => state.status?.version ?? '')
  const { condition, host, remote } = status
  if (condition.kind === 'ready') return null
  const failed = condition.kind === 'failed'
  const message = failed
    ? failureSummary(condition.failure)
    : condition.kind === 'outdated'
      ? `The host has ${condition.version}, this app is ${appVersion}.`
      : null
  return (
    <InspectorSection spacing={10}>
      <div className={styles.header} role="status">
        {condition.kind === 'starting' ? (
          <BrailleSpinner size={12} tint="var(--accent)" />
        ) : (
          <Icon name="warning" size={11.5} style={{ color: failed ? 'var(--danger)' : 'var(--warning)' }} />
        )}
        <h3 className={styles.title}>{conditionTitle(condition, host)}</h3>
        <InspectorMenu
          label="Backend options"
          items={() => [
            { label: 'Backend details…', icon: 'remoteHost', onSelect: showDetails },
            { label: 'Open Settings', icon: 'settings', onSelect: () => openBackendSettings(host) },
          ]}
        />
      </div>
      {message !== null ? <InspectorNote tint="var(--text-secondary)">{message}</InspectorNote> : null}
      {failed && remote?.hint ? <InspectorNote maxLines={null}>{remote.hint}</InspectorNote> : null}
      {condition.kind === 'starting' ? null : (
        <div className={styles.actions}>{host ? <RemoteActions host={host} remote={remote} outdated={condition.kind === 'outdated'} /> : <LocalActions />}</div>
      )}
    </InspectorSection>
  )
}

function LocalActions() {
  const starting = useApp((state) => state.backendStarting)
  return (
    <>
      <AppButton kind="primary" height={28} disabled={starting} onClick={() => void useApp.getState().restartBackend()}>
        Retry
      </AppButton>
      <AppButton height={28} disabled={starting} onClick={() => void useApp.getState().chooseBackendBinary()}>
        Choose binary…
      </AppButton>
    </>
  )
}

function RemoteActions({ host, remote, outdated }: { host: SSHHost; remote: RemoteConnection | null; outdated: boolean }) {
  const busy = useApp((state) => projectsOn(state, host.id).some((project) => project.isRunning))
  const installing = remote?.installing === true
  const needsCtx = remote?.needsCtx === true
  const install = async () => {
    const result = await useApp.getState().installCtx(host)
    if (!result.ok) toasts.push({ message: `Could not install ctx on ${hostDisplayName(host)}.`, level: 'error', details: result.message })
  }
  return (
    <>
      {outdated || needsCtx ? (
        <AppButton kind="primary" height={28} loading={installing} disabled={busy} onClick={() => void install()}>
          {outdated ? 'Update ctx' : 'Install ctx'}
        </AppButton>
      ) : null}
      {outdated ? null : (
        <AppButton kind={needsCtx ? 'outline' : 'primary'} height={28} disabled={installing} onClick={() => void useApp.getState().reconnectHost(host)}>
          Reconnect
        </AppButton>
      )}
    </>
  )
}

function conditionTitle(condition: BackendCondition, host: SSHHost | null): string {
  const name = host ? hostDisplayName(host) : null
  switch (condition.kind) {
    case 'ready':
      return ''
    case 'starting':
      return name === null ? 'Starting the backend…' : `Connecting to ${name}…`
    case 'disconnected':
      return name === null ? 'Disconnected' : `Disconnected from ${name}`
    case 'outdated':
      return name === null ? 'ctx is out of date' : `ctx is out of date on ${name}`
    case 'failed': {
      const title = describe(condition.failure).title
      return name === null ? title : `${title} on ${name}`
    }
  }
}

/** `BackendFailurePanel.summary(for:)`. */
function failureSummary(failure: BackendFailure): string {
  return failure.kind === 'incompatible' ? `Too old: ${abbreviatedPath(failure.found)}` : describe(failure).summary
}

// MARK: - Details

/** Lines of the log on show; Copy log takes all of it. */
const SHOWN_LINES = 300
const NO_LINES: LogLine[] = []

/** "Backend details…": what is running, with which settings, and its log (`BackendSheet`). */
export function BackendSheet({ open, onClose }: { open: boolean; onClose: () => void }) {
  const status = useBackendStatus()
  const { condition, config, host, remote } = status
  const lines = useApp((state) => (open ? state.backendLog : NO_LINES))
  const log = open ? [...lines.map(logLine), ...((host === null ? backend : remote?.client)?.stderrLog ?? [])] : []
  return (
    <Sheet
      open={open}
      onClose={onClose}
      onReturn={onClose}
      initialFocus="sheet"
      width={480}
      title="Backend"
      subtitle={(host ? `${hostDisplayName(host)} · ` : '') + status.label}
      footer={
        <>
          <AppButton
            className={styles.leading}
            onClick={() => {
              onClose()
              openBackendSettings(host)
            }}
          >
            Open Settings
          </AppButton>
          <AppButton disabled={log.length === 0} onClick={() => useApp.getState().copyToPasteboard(log.join('\n'))}>
            Copy log
          </AppButton>
          <AppButton kind="primary" onClick={onClose}>
            Done
          </AppButton>
        </>
      }
    >
      <div className={styles.details}>
        <div className={styles.facts}>
          {condition.kind === 'failed' ? <InspectorNote tint="var(--danger)">{describe(condition.failure).detail}</InspectorNote> : null}
          {config ? <ConfigRows config={config} /> : null}
        </div>
        <LogBox log={log} />
      </div>
    </Sheet>
  )
}

function ConfigRows({ config }: { config: InitializeResult }) {
  const project = useApp(selectedProject)
  const profile = useProjectValue(project, (p) => p.info.permission_profile, null)
  const model = useApp((state) => state.modelDisplayName(config.model.name))
  return (
    <>
      {config.model.name.length > 0 ? <InspectorRow label="Default model" value={model} /> : null}
      {project && profile !== null ? <InspectorRow label={`Permissions in ${project.name}`} value={approvalModeLabel(profile)} /> : null}
      <InspectorRow label="Data folder" value={<MiddleText text={abbreviatedPath(config.data_dir)} />} />
      <InspectorRow label="Settings file" value={<MiddleText text={abbreviatedPath(config.config_file)} />} />
    </>
  )
}

function LogBox({ log }: { log: string[] }) {
  const ref = useRef<HTMLDivElement>(null)
  const text = log.slice(-SHOWN_LINES).join('\n')
  useEffect(() => {
    const box = ref.current
    if (box) box.scrollTop = box.scrollHeight
  }, [text])
  return (
    <div ref={ref} className={cx(styles.log, log.length === 0 && styles.emptyLog, 'selectable')} role="log" aria-label="Backend log" tabIndex={0}>
      {log.length === 0 ? 'Nothing logged yet.' : text}
    </div>
  )
}

/** What the app logged about its backends: "12:04:31  error: …". */
function logLine(line: LogLine): string {
  const level = line.level.toLowerCase()
  return `${line.date.toLocaleTimeString()}  ${level === 'info' ? '' : `${level}: `}${line.text}`
}
