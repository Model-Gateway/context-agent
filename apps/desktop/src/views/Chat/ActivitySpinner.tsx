// `ActivitySpinner` of apps/macos/ContextAgent/Views/Chat/ActivityView.swift.

import { useState } from 'react'
import styles from './ActivitySpinner.module.css'

export interface ActivitySpinnerProps {
  /** Diameter in px; 12 by default. */
  size?: number
  /** Any CSS colour; `var(--accent)` by default. */
  tint?: string
  className?: string
}

const LINE_WIDTH = 1.5

/// An arc that turns once a second (it stands still with Reduce Motion).
/// Its angle comes from the clock, so a spinner drawn anew does not start over.
export function ActivitySpinner({ size = 12, tint = 'var(--accent)', className }: ActivitySpinnerProps) {
  const [phase] = useState(() => Date.now() % 1000)
  const centre = size / 2
  const radius = (size - LINE_WIDTH) / 2
  const circumference = 2 * Math.PI * radius
  return (
    <svg
      role="img"
      aria-label="Working"
      width={size}
      height={size}
      viewBox={`0 0 ${size} ${size}`}
      className={[styles.spinner, className ?? ''].filter(Boolean).join(' ')}
      style={{ animationDelay: `-${phase}ms` }}
    >
      <circle
        cx={centre}
        cy={centre}
        r={radius}
        fill="none"
        stroke={tint}
        strokeWidth={LINE_WIDTH}
        strokeLinecap="round"
        strokeDasharray={`${0.7 * circumference} ${circumference}`}
      />
    </svg>
  )
}
