import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent } from 'react'
import styles from './ResizeHandle.module.css'

/** The pane's current size across the handle, and the one a double-click restores. */
type Extent = { size: number; defaultSize: number } | { width: number; defaultWidth: number }

export type ResizeHandleProps = Extent & {
  min: number
  max: number
  onResize: (size: number) => void
  /**
   * The side of the pane the strip lies on; dragging away from the pane makes
   * it larger. Put the handle before the pane for `leading` and `top`, after
   * it for `trailing` and `bottom`.
   */
  edge?: 'leading' | 'trailing' | 'top' | 'bottom'
  /** Accessible name; "Resize pane" by default. */
  label?: string
  className?: string
}

/**
 * An invisible 8 px strip over the edge between two panes, taking no room in
 * their flex container: dragging it resizes the pane it belongs to, a
 * double-click restores the default size. With the keyboard the arrows move
 * it 8 px (32 with Shift) and Home and End go to the limits.
 */
export function ResizeHandle({ min, max, onResize, edge = 'leading', label = 'Resize pane', className, ...extent }: ResizeHandleProps) {
  const size = 'size' in extent ? extent.size : extent.width
  const defaultSize = 'size' in extent ? extent.defaultSize : extent.defaultWidth
  const vertical = edge === 'leading' || edge === 'trailing'
  /** Moving the handle right or down grows the pane before it and shrinks the one after it. */
  const sign = edge === 'trailing' || edge === 'bottom' ? 1 : -1
  const start = useRef<{ at: number; size: number } | null>(null)
  const [dragging, setDragging] = useState(false)

  const resize = (next: number) => onResize(Math.min(Math.max(Math.round(next), min), max))

  // The pointer can outrun the strip mid-drag.
  useEffect(() => {
    if (!dragging) return
    const previous = document.body.style.cursor
    document.body.style.cursor = vertical ? 'col-resize' : 'row-resize'
    return () => {
      document.body.style.cursor = previous
    }
  }, [dragging, vertical])

  const position = (event: PointerEvent) => (vertical ? event.clientX : event.clientY)

  const onPointerDown = (event: PointerEvent<HTMLDivElement>) => {
    if (event.button !== 0) return
    event.preventDefault()
    event.currentTarget.setPointerCapture(event.pointerId)
    start.current = { at: position(event), size }
    setDragging(true)
  }

  const onPointerMove = (event: PointerEvent<HTMLDivElement>) => {
    const origin = start.current
    if (origin) resize(origin.size + sign * (position(event) - origin.at))
  }

  const onPointerUp = (event: PointerEvent<HTMLDivElement>) => {
    if (!start.current) return
    start.current = null
    setDragging(false)
    if (event.currentTarget.hasPointerCapture(event.pointerId)) event.currentTarget.releasePointerCapture(event.pointerId)
  }

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    const step = event.shiftKey ? 32 : 8
    const targets: Record<string, number | undefined> = {
      [vertical ? 'ArrowLeft' : 'ArrowUp']: size - sign * step,
      [vertical ? 'ArrowRight' : 'ArrowDown']: size + sign * step,
      Home: min,
      End: max,
      Enter: defaultSize,
    }
    const next = targets[event.key]
    if (next === undefined) return
    event.preventDefault()
    resize(next)
  }

  return (
    <div
      role="separator"
      aria-orientation={vertical ? 'vertical' : 'horizontal'}
      aria-label={label}
      aria-valuemin={min}
      aria-valuemax={max}
      aria-valuenow={size}
      tabIndex={0}
      className={[styles.handle, vertical ? styles.vertical : styles.horizontal, className ?? ''].filter(Boolean).join(' ')}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={onPointerUp}
      onPointerCancel={onPointerUp}
      onDoubleClick={() => resize(defaultSize)}
      onKeyDown={onKeyDown}
    />
  )
}
