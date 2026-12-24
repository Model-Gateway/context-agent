// Port of apps/macos/ContextAgent/Views/Composer/EffortSlider.swift: the
// model picker's effort section and its slider.

import { useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent, type Ref } from 'react'
import { Tooltip } from '../../components/Tooltip'
import { EFFORT_AUTO, EFFORT_ULTRA, effortLevel, effortStops, type EffortLevel } from '../../models/effortLevel'
import { useApp } from '../../state/app'
import { useEffort, type EffortSelection } from './effortSelection'
import styles from './EffortSlider.module.css'

export interface EffortSectionProps {
  selection: EffortSelection
  /** What the model accepts (`ModelsDevInfo.effortLevels`). */
  offered: readonly string[] | null | undefined
  sliderRef?: Ref<HTMLDivElement>
}

/// `EffortSection`: "Effort High", the Auto switch and the slider. Ultra
/// (which also deploys sub-agents) turns it purple; on Auto there is no handle.
export function EffortSection({ selection, offered, sliderRef }: EffortSectionProps) {
  const value = useEffort(selection)
  const ready = useApp((state) => state.connection.kind === 'ready')
  const level = effortLevel(value)
  const stops = effortStops(offered, value)
  const isAuto = level.value === EFFORT_AUTO.value
  return (
    <div className={styles.section}>
      <div className={styles.header}>
        <span className={styles.label}>Effort</span>
        <span className={styles.level} style={level.value === EFFORT_ULTRA.value ? { color: 'var(--ultra)' } : undefined}>
          {isAuto ? 'Chosen by the model' : level.title}
        </span>
        <span className={styles.space} />
        <Tooltip content="Let the model decide how much to think">
          <button
            type="button"
            role="switch"
            aria-checked={isAuto}
            aria-label="Automatic effort"
            tabIndex={-1}
            disabled={!ready}
            className={styles.auto}
            // The keyboard stays with the search field or the slider.
            onMouseDown={(event) => event.preventDefault()}
            onClick={() => selection.setAuto(!isAuto, stops)}
          >
            Auto
            <span className={[styles.switch, isAuto ? styles.switchOn : ''].filter(Boolean).join(' ')} aria-hidden="true" />
          </button>
        </Tooltip>
      </div>
      <EffortSlider ref={sliderRef} selection={selection} stops={stops} disabled={!ready} />
      <div className={styles.ends} aria-hidden="true">
        <span>Faster</span>
        <span>Smarter</span>
      </div>
    </div>
  )
}

export interface EffortSliderProps {
  selection: EffortSelection
  /** `effortStops(offered, value)`. */
  stops: readonly EffortLevel[]
  disabled?: boolean
  ref?: Ref<HTMLDivElement>
}

/** Gathers a row of key presses into one change of the configuration. */
const KEY_DELAY_MS = 400

/// `EffortTrack`: a thick track with a dot per level, filled up to a round
/// handle. Drag, click, or arrow keys while it has the focus; Home and End
/// go to the ends, Space switches Auto.
export function EffortSlider({ selection, stops, disabled = false, ref }: EffortSliderProps) {
  const level = effortLevel(useEffort(selection))
  const index = stops.findIndex((stop) => stop.value === level.value)
  const dragging = useRef(false)
  /** By keyboard (a press does not focus it): the tooltip would cover the slider's ends. */
  const [focused, setFocused] = useState(false)

  /** The centre of a stop, 0…1 between the ends; a lone one sits at the strong end. */
  const fraction = (stop: number) => (stops.length > 1 ? stop / (stops.length - 1) : 1)
  const centre = (stop: number) => `calc(12px + ${fraction(stop)} * (100% - 24px))`

  const nearest = (event: PointerEvent<HTMLDivElement>): string => {
    const box = event.currentTarget.getBoundingClientRect()
    const at = (event.clientX - box.left - 12) / Math.max(1, box.width - 24)
    const stop = stops.length > 1 ? Math.round(Math.min(Math.max(at, 0), 1) * (stops.length - 1)) : 0
    return stops[stop]?.value ?? ''
  }

  const onPointerDown = (event: PointerEvent<HTMLDivElement>) => {
    if (event.button !== 0 || disabled) return
    dragging.current = true
    event.currentTarget.setPointerCapture(event.pointerId)
    selection.preview(nearest(event))
  }
  const onPointerMove = (event: PointerEvent<HTMLDivElement>) => {
    if (dragging.current) selection.preview(nearest(event))
  }
  const onPointerEnd = (event: PointerEvent<HTMLDivElement>) => {
    if (!dragging.current) return
    dragging.current = false
    selection.choose(nearest(event))
  }

  /// A step from Auto lands on the level it was switched on from. Counts
  /// from the value now, not the one drawn: quick keys outrun the drawing.
  const step = (by: number) => {
    const from = stops.findIndex((stop) => stop.value === selection.value)
    if (from < 0) return selection.setAuto(false, stops)
    const next = Math.min(Math.max(from + by, 0), stops.length - 1)
    if (next !== from) jump(stops[next])
  }
  const jump = (to: EffortLevel | undefined) => {
    if (to) selection.choose(to.value, KEY_DELAY_MS)
  }

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (disabled || event.metaKey || event.ctrlKey || event.altKey) return
    switch (event.key) {
      case 'ArrowLeft':
      case 'ArrowDown':
        step(-1)
        break
      case 'ArrowRight':
      case 'ArrowUp':
        step(1)
        break
      case 'Home':
        jump(stops[0])
        break
      case 'End':
        jump(stops.at(-1))
        break
      case ' ':
        selection.setAuto(selection.value !== '', stops)
        break
      default:
        return
    }
    event.preventDefault()
    event.stopPropagation()
  }

  const isAuto = index < 0
  return (
    <Tooltip content={level.description} disabled={focused}>
      <div
        ref={ref}
        role="slider"
        tabIndex={0}
        aria-label="Effort"
        aria-valuemin={0}
        aria-valuemax={stops.length - 1}
        aria-valuenow={Math.max(index, 0)}
        aria-valuetext={isAuto ? 'Automatic, chosen by the model' : level.title}
        aria-description="Lower is faster, higher is smarter"
        aria-disabled={disabled || undefined}
        className={styles.track}
        style={{ '--effort-tint': level.value === EFFORT_ULTRA.value ? 'var(--ultra)' : 'var(--accent)' } as CSSProperties}
        onFocus={() => setFocused(true)}
        onBlur={() => setFocused(false)}
        onMouseDown={(event) => event.preventDefault()}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={onPointerEnd}
        onPointerCancel={onPointerEnd}
        onKeyDown={onKeyDown}
      >
        {isAuto ? null : <span className={styles.fill} style={{ width: `calc(24px + ${fraction(index)} * (100% - 24px))` }} />}
        {stops.map((stop, at) =>
          at === index ? null : <span key={stop.value} className={[styles.dot, at < index ? styles.dotFilled : ''].filter(Boolean).join(' ')} style={{ left: centre(at) }} />,
        )}
        {isAuto ? null : <span className={styles.knob} style={{ left: centre(index) }} />}
      </div>
    </Tooltip>
  )
}
