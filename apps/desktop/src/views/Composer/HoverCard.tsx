// Port of apps/macos/ContextAgent/Views/Composer/HoverCardPanel.swift.

import { useLayoutEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import { createPortal } from 'react-dom'
import styles from './HoverCard.module.css'

export interface HoverCardProps {
  /** The hovered chip. */
  anchor: HTMLElement
  children: ReactNode
}

/** Gap between the card and its anchor, in px. */
const GAP = 6
/** The card stays this far inside the window, in px. */
const MARGIN = 8

/// `HoverCardPanel`: a card floated under `anchor`, leading edges aligned;
/// above it when the window ends first. It never takes the pointer or the
/// focus.
export function HoverCard({ anchor, children }: HoverCardProps) {
  const ref = useRef<HTMLDivElement>(null)
  const [position, setPosition] = useState<{ top: number; left: number } | null>(null)

  useLayoutEffect(() => {
    const card = ref.current
    if (!card) return
    const size = card.getBoundingClientRect()
    const row = anchor.getBoundingClientRect()
    const left = Math.max(MARGIN, Math.min(row.left, window.innerWidth - MARGIN - size.width))
    let top = row.bottom + GAP
    if (top + size.height > window.innerHeight - MARGIN) top = Math.max(MARGIN, row.top - GAP - size.height)
    setPosition((previous) => (previous && previous.top === top && previous.left === left ? previous : { top, left }))
  })

  const style: CSSProperties = position ?? { top: 0, left: 0, visibility: 'hidden' }
  return createPortal(
    <div ref={ref} className={styles.card} style={style}>
      {children}
    </div>,
    document.body,
  )
}
