// What the Inspector's sections are made of (InspectorSection.swift): flat
// blocks between hairlines, a heading with a value or a "…" menu at its end,
// and "label … value" rows.

import type { HTMLAttributes, ReactNode, Ref } from 'react'
import { MenuButton, type MenuItems } from '../../components/Menu'
import { Tooltip } from '../../components/Tooltip'
import { TranscriptFormat } from '../../models/transcript'
import { Icon } from '../../theme/icons'
import { cx } from './inspectorShared'
import styles from './InspectorSection.module.css'

export interface InspectorSectionProps {
  /** Between its lines, 8 px by default. */
  spacing?: number
  /** No hairline under it. */
  isLast?: boolean
  children: ReactNode
}

/** One section: 16 px at the sides, 14 above and below, a hairline under it. */
export function InspectorSection({ spacing = 8, isLast = false, children }: InspectorSectionProps) {
  return (
    <section className={cx(styles.section, !isLast && styles.hairline)} style={{ gap: spacing }}>
      {children}
    </section>
  )
}

/** "Context ······ 24K of 1M  …" */
export function InspectorHeading({ title, children }: { title: string; children?: ReactNode }) {
  return (
    <div className={styles.heading}>
      <h3 className={styles.title}>{title}</h3>
      <span className={styles.spacer} />
      {children}
    </div>
  )
}

export interface InspectorRowProps {
  label: string
  /** Text, or what stands in for it. */
  value: ReactNode
  tint?: string
  /** Lines the value may take, 1 by default. */
  lines?: number
  help?: string
}

/** "label ····· value" */
export function InspectorRow({ label, value, tint, lines = 1, help }: InspectorRowProps) {
  const row = (
    <div className={styles.row}>
      <span className={styles.label}>{label}</span>
      <span className={cx(styles.value, lines === 1 && styles.oneLine)} style={{ color: tint, WebkitLineClamp: lines === 1 ? undefined : lines }}>
        {value}
      </span>
    </div>
  )
  return help ? <Tooltip content={help}>{row}</Tooltip> : row
}

/** The "…" at the end of a heading. */
export function InspectorMenu({ label, items }: { label: string; items: () => MenuItems }) {
  return (
    <MenuButton items={items} align="end" help={label} aria-label={label}>
      <span className={styles.menu}>
        <Icon name="more" size={11.5} />
      </span>
    </MenuButton>
  )
}

export interface InspectorNoteProps extends HTMLAttributes<HTMLParagraphElement> {
  tint?: string
  /** Four lines by default; null shows all of it. */
  maxLines?: number | null
  ref?: Ref<HTMLParagraphElement>
}

/** A quiet or a warning line of a section. */
export function InspectorNote({ tint = 'var(--text-tertiary)', maxLines = 4, className, style, ...rest }: InspectorNoteProps) {
  return <p {...rest} className={cx(styles.note, maxLines !== null && styles.clamped, 'selectable', className)} style={{ color: tint, WebkitLineClamp: maxLines ?? undefined, ...style }} />
}

export const InspectorFormat = {
  /** 340 → "340", 4_100 → "4.1K", 24_000 → "24K", 1_047_576 → "1M". */
  tokens(count: number): string {
    return TranscriptFormat.tokens(count).toUpperCase().replace('.0M', 'M')
  },
  /** "1 file", "4 files". */
  count(count: number, noun: string): string {
    return `${count} ${noun}${count === 1 ? '' : 's'}`
  },
}
