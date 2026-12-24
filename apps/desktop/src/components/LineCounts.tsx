import styles from './LineCounts.module.css'

export interface LineCountsProps {
  added?: number | null
  removed?: number | null
  /** 500 by default. */
  weight?: number
  className?: string
}

/** "+38 −4": lines added and removed. Zero and unknown counts are left out. */
export function LineCounts({ added, removed, weight = 500, className }: LineCountsProps) {
  if (!added && !removed) return null
  return (
    <span role="img" aria-label={spokenLineCounts(added, removed)} className={[styles.counts, className ?? ''].filter(Boolean).join(' ')} style={{ fontWeight: weight }}>
      {added ? <span className={styles.added}>+{added}</span> : null}
      {removed ? <span className={styles.removed}>−{removed}</span> : null}
    </span>
  )
}

/** "38 lines added, 4 removed", for the accessible name of a row that shows the counts. */
export function spokenLineCounts(added?: number | null, removed?: number | null): string {
  const parts: string[] = []
  if (added !== undefined && added !== null) parts.push(`${added} line${added === 1 ? '' : 's'} added`)
  if (removed) parts.push(`${removed} removed`)
  return parts.join(', ')
}
