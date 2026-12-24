import { useEffect } from 'react'
import { modelStatErrorRateLabel, type ModelSettings, type ModelStat } from '../../backend/types'
import { LabLogo } from '../../components/ModelLogo'
import { Skeleton } from '../../components/Skeleton'
import { Tooltip } from '../../components/Tooltip'
import { modelsDev, modelsDevMoney, modelsDevTokens, useModelsDevVersion, type ModelsDevInfo } from '../../models/modelsDev'
import { useApp, useProjectValue } from '../../state/app'
import { useGatewayRoutingActive } from '../../state/gateway'
import type { ProjectState } from '../../state/project'
import { InspectorMenu, InspectorRow, InspectorSection } from './InspectorSection'
import { MiddleText } from './MiddleText'
import styles from './ModelSection.module.css'

/**
 * The selected project's model (ModelSection.swift): its lab's logo, name and
 * maker, then what models.dev and ModelGateway know about it. Rows still
 * loading keep their place, rows nobody has a value for are left out.
 */
export function ModelSection({ project, showBackend }: { project: ProjectState; showBackend: () => void }) {
  useModelsDevVersion()
  const model = useProjectValue(project, (p) => p.info.model, '')
  const settings = useApp((state) => state.config?.model ?? null)
  const routing = useGatewayRoutingActive()
  const stat = useApp((state) => state.modelStat(model, project))
  // The gateway's numbers come with the project's model list.
  const listPending = useProjectValue(project, (p) => p.models.loading && p.models.lastLoaded === null, false)

  // Usually loaded with the project; a remote one that never connected would
  // otherwise keep its placeholders. A no-op once it is loaded.
  useEffect(() => {
    void modelsDev.load()
  }, [project])

  const info = useApp.getState().modelInfo(model)
  const name = useApp.getState().modelDisplayName(model)
  const loading = info === null && modelsDev.isLoading
  const maker = info?.labName ?? (loading || model === name ? null : model)
  const about = info?.description ? `${model}\n${info.description}` : model
  const rows = modelRows({ model, info, stat, settings, loading, waiting: stat === null && routing && listPending })

  return (
    <InspectorSection spacing={12}>
      <div className={styles.header}>
        <ModelTile labId={info?.labId ?? null} loading={loading} />
        <Tooltip content={<span className={styles.about}>{about}</span>}>
          <div className={styles.names} role="heading" aria-level={3}>
            <MiddleText text={name} className={styles.name} />
            {maker !== null ? (
              <MiddleText text={maker} className={styles.maker} />
            ) : loading ? (
              <span className={styles.makerPlaceholder}>
                <Skeleton.Bar width={56} height={8} />
              </span>
            ) : null}
          </div>
        </Tooltip>
        <InspectorMenu
          label="Model options"
          items={() => [
            {
              label: 'Change model…',
              icon: 'model',
              onSelect: () => {
                const state = useApp.getState()
                if (!state.modelPickerVisible) state.toggleModelPicker()
              },
            },
            { label: 'Copy model ID', icon: 'copy', onSelect: () => useApp.getState().copyToPasteboard(model) },
            { type: 'separator' },
            { label: 'Backend details…', icon: 'remoteHost', onSelect: showBackend },
          ]}
        />
      </div>
      {rows.length > 0 ? (
        <div className={styles.rows}>
          {rows.map((row) => (
            <InspectorRow
              key={row.label}
              label={row.label}
              lines={2}
              tint={row.tint}
              value={row.value ?? <Skeleton.Bar width={44} height={8} className={styles.valuePlaceholder} />}
            />
          ))}
        </div>
      ) : null}
    </InspectorSection>
  )
}

/** The logo on its 32 px tile, which stays blank until the picture is there. */
function ModelTile({ labId, loading }: { labId: string | null; loading: boolean }) {
  const src = labId !== null && modelsDev.isLogoLoading(labId) ? modelsDev.logo(labId) : null
  return (
    <span className={styles.tile} aria-hidden="true">
      {loading ? null : labId !== null && src !== null ? (
        <img className={styles.probe} src={src} alt="" onLoad={() => modelsDev.markLogoLoaded(labId)} onError={() => modelsDev.markLogoFailed(labId)} />
      ) : (
        <LabLogo labId={labId} size={18} tint="var(--text-primary)" />
      )}
    </span>
  )
}

// MARK: - Facts

interface ModelRow {
  label: string
  /** Null while it is loading. */
  value: string | null
  tint?: string
}

interface ModelFacts {
  model: string
  info: ModelsDevInfo | null
  stat: ModelStat | null
  settings: ModelSettings | null
  loading: boolean
  /** ModelGateway's numbers are on their way. */
  waiting: boolean
}

/** What the section says about a model (`ModelFacts.rows`). */
function modelRows({ model, info, stat, settings, loading, waiting }: ModelFacts): ModelRow[] {
  const rows: ModelRow[] = []
  const add = (label: string, value: string | null, isLoading: boolean, tint?: string) => {
    if (value !== null || isLoading) rows.push({ label, value, tint })
  }
  // What runs are sized for, when models.dev does not list the model.
  const contextWindow = info?.contextWindow ?? (settings?.name === model ? (settings.effective_context_window ?? settings.context_window) : null)
  add('Context', contextWindow === null ? null : modelsDevTokens(contextWindow), loading)
  add('Output', info?.maxOutput == null ? null : modelsDevTokens(info.maxOutput), loading)
  add('Knowledge', info?.knowledge == null ? null : month(info.knowledge), loading)
  // Not the list price first and the billed one a moment later.
  add('Price per 1M', waiting ? null : price(stat, info), loading || waiting)
  // Agent runs need tools, so a model without them says so.
  add('Capabilities', info ? capabilities(info) : null, loading, info && !info.toolCall ? 'var(--warning)' : undefined)
  const rate = stat?.error_rate_24h ?? 0
  add('Errors, 24 h', stat ? modelStatErrorRateLabel(stat) : null, waiting, rate < 5 ? undefined : rate < 20 ? 'var(--warning)' : 'var(--danger)')
  const savings = Math.round(stat?.savings_percent ?? 0)
  add('Savings', savings >= 1 ? `${savings}%` : null, waiting, 'var(--success)')
  return rows
}

function capabilities(info: ModelsDevInfo): string {
  const parts = [info.toolCall ? 'Tools' : 'No tools']
  if (info.reasoning) parts.push('reasoning')
  if (info.vision) parts.push('vision')
  if (info.openWeights) parts.push('open weights')
  return parts.join(', ')
}

/** "$4 in · $20 out": what ModelGateway bills, else models.dev's list price. */
function price(stat: ModelStat | null, info: ModelsDevInfo | null): string | null {
  if (stat?.output_price != null) {
    const out = `${modelsDevMoney(stat.output_price)} out`
    return stat.input_price != null ? `${modelsDevMoney(stat.input_price)} in · ${out}` : out
  }
  if (info?.inputCost == null || info.outputCost == null) return null
  return `${modelsDevMoney(info.inputCost)} in · ${modelsDevMoney(info.outputCost)} out`
}

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']

/** "2024-04" and "2024-04-30" → "Apr 2024"; anything else as it is. */
function month(date: string): string {
  const [year, number] = date.split('-')
  const name = MONTHS[Number(number) - 1]
  return name === undefined ? date : `${name} ${year}`
}
