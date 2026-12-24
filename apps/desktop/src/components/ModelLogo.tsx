import type { ReactElement } from 'react'
import { modelsDev, useModelsDevVersion } from '../models/modelsDev'
import { useApp } from '../state/app'
import { Icon } from '../theme/icons'
import styles from './ModelLogo.module.css'

export interface ModelLogoProps {
  modelId: string
  /** 12 px by default. */
  size?: number
  /** Any CSS colour; `var(--text-secondary)` by default. */
  tint?: string
}

/** The logo of the lab behind a model, from models.dev; the model glyph without one. Decorative. */
export function ModelLogo({ modelId, size, tint }: ModelLogoProps): ReactElement {
  useModelsDevVersion()
  // Which entry a model has depends on the endpoint too.
  useApp((state) => state.config?.model.base_url ?? '')
  return <LabLogo labId={useApp.getState().modelInfo(modelId)?.labId ?? null} size={size} tint={tint} />
}

export interface LabLogoProps {
  /** `ModelsDevInfo.labId`, or null for the model glyph. */
  labId: string | null
  size?: number
  tint?: string
}

/** A lab's logo in one colour, inside a square of `size`. */
export function LabLogo({ labId, size = 12, tint = 'var(--text-secondary)' }: LabLogoProps): ReactElement {
  useModelsDevVersion()
  const src = labId === null ? null : modelsDev.logo(labId)
  if (labId === null || src === null) {
    return (
      <span className={styles.box} style={{ width: size, height: size, color: tint }} aria-hidden="true">
        <Icon name="model" size={size * 0.8} />
      </span>
    )
  }
  const mask = `url("${src}") center / contain no-repeat`
  return (
    <span className={styles.box} style={{ width: size, height: size }} aria-hidden="true">
      <span className={styles.mask} style={{ background: tint, mask, WebkitMask: mask }} />
      {/* A mask reports no load failure; this hidden picture does. */}
      <img className={styles.probe} src={src} alt="" onError={() => modelsDev.markLogoFailed(labId)} />
    </span>
  )
}
