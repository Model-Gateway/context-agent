// Port of apps/macos/ContextAgent/Views/Sidebar/SidebarReorder.swift:
// dragging the sidebar's rows to another place. The order itself is in
// models/sidebarOrder.ts. Pointer events rather than HTML drag and drop: the
// window takes those for files (`dragDropEnabled` in tauri.conf.json).

import { useEffect, useRef, useState, type CSSProperties, type PointerEvent, type ReactNode } from 'react'
import { flushSync } from 'react-dom'
import styles from './SidebarReorder.module.css'

/** The gap between two rows (`.sections`, `.group`). */
export const ROW_SPACING = 1
/** `sidebarRow`'s height. */
export const ROW_HEIGHT = 32
/** How far the pointer moves before a press is a drag. */
const THRESHOLD = 5
const SETTLE_MS = 150

export interface ReorderableRow {
  id: string
  height: number
  content: ReactNode
}

export interface ReorderableRowsProps {
  rows: readonly ReorderableRow[]
  /** The last place a row may take, while the rest of the list is folded away; null: any. */
  lastTarget?: number | null
  /** The row with this id was dropped at this index of `rows`. */
  onMove: (id: string, index: number) => void
}

/** The row in hand, how far it moved and the place it would take. */
interface Held {
  id: string
  source: number
  target: number
  distance: number
  settling: boolean
}

/** One press of the mouse on a row. */
interface Press {
  id: string
  pointerId: number
  startY: number
  pointerY: number
  startScroll: number
  scroller: HTMLElement | null
  /** The list as it was when the drag began. */
  heights: number[]
  source: number
  dragging: boolean
}

/** How far a row travels from one place to another past the rows between them. */
function shift(heights: readonly number[], from: number, to: number): number {
  const total = (start: number, end: number) => heights.slice(start, end).reduce((sum, height) => sum + height + ROW_SPACING, 0)
  return to > from ? total(from + 1, to + 1) : -total(to, from)
}

/** The place of the row in hand: a neighbour makes way once the row's leading edge passes its middle. */
function placeOf(heights: readonly number[], source: number, distance: number, lastTarget: number | null): number {
  const own = heights[source] ?? ROW_HEIGHT
  const top = distance - shift(heights, source, 0)
  let place = source
  let y = 0
  heights.forEach((height, index) => {
    const middle = y + height / 2
    if (index > source && top + own > middle) place += 1
    if (index < source && top < middle) place -= 1
    y += height + ROW_SPACING
  })
  return lastTarget !== null && place > lastTarget ? Math.max(lastTarget, Math.min(source, place)) : place
}

function scrollerOf(element: HTMLElement): HTMLElement | null {
  for (let node = element.parentElement; node; node = node.parentElement) {
    if (/auto|scroll/.test(getComputedStyle(node).overflowY)) return node
  }
  return null
}

/// `ReorderableRows`: the rows of one list, which can be dragged to another
/// place in it. A press inside `[data-no-reorder]` or a text field never drags.
export function ReorderableRows({ rows, lastTarget = null, onMove }: ReorderableRowsProps) {
  const [held, setHeld] = useState<Held | null>(null)
  const press = useRef<Press | null>(null)
  const heldRef = useRef<Held | null>(null)
  /** The click that ends a drag is not a click on the row. */
  const swallowClick = useRef(false)
  const stopDragging = useRef<(() => void) | null>(null)
  const settleTimer = useRef<number | undefined>(undefined)
  const latest = useRef({ lastTarget, onMove })
  useEffect(() => {
    latest.current = { lastTarget, onMove }
  })
  useEffect(
    () => () => {
      stopDragging.current?.()
      window.clearTimeout(settleTimer.current)
    },
    [],
  )

  const hold = (next: Held | null) => {
    heldRef.current = next
    setHeld(next)
  }

  const update = (current: Press) => {
    const { heights, source } = current
    const moved = current.pointerY - current.startY + (current.scroller?.scrollTop ?? 0) - current.startScroll
    // The row stays within its own list.
    const distance = Math.min(Math.max(moved, shift(heights, source, 0)), shift(heights, source, heights.length - 1))
    const target = placeOf(heights, source, distance, latest.current.lastTarget)
    const before = heldRef.current
    if (before?.id === current.id && before.distance === distance && before.target === target) return
    hold({ id: current.id, source, target, distance, settling: false })
  }

  /** The row settles into its place, then the list takes the new order. */
  const finish = (cancelled: boolean) => {
    const current = press.current
    const row = heldRef.current
    stopDragging.current?.()
    if (!current?.dragging || !row) return
    swallowClick.current = true
    window.setTimeout(() => (swallowClick.current = false), 0)
    const target = cancelled ? row.source : row.target
    hold({ ...row, target, distance: shift(current.heights, row.source, target), settling: true })
    settleTimer.current = window.setTimeout(() => {
      // In one render: the new order takes over from the offsets.
      flushSync(() => {
        if (target !== row.source) latest.current.onMove(row.id, target)
        hold(null)
      })
    }, SETTLE_MS)
  }

  const begin = (event: PointerEvent<HTMLDivElement>, id: string) => {
    if (event.button !== 0 || event.pointerType === 'touch' || rows.length < 2 || heldRef.current !== null) return
    if ((event.target as Element).closest('[data-no-reorder], input')) return
    stopDragging.current?.()
    const element = event.currentTarget
    const scroller = scrollerOf(element)
    const current: Press = {
      id,
      pointerId: event.pointerId,
      startY: event.clientY,
      pointerY: event.clientY,
      startScroll: scroller?.scrollTop ?? 0,
      scroller,
      heights: rows.map((row) => row.height),
      source: rows.findIndex((row) => row.id === id),
      dragging: false,
    }
    press.current = current

    // While a row is in hand: scrolls when the pointer is at the list's top
    // or bottom edge, and follows the scroll wheel.
    let frame = 0
    const tick = () => {
      if (current.scroller) {
        const box = current.scroller.getBoundingClientRect()
        const edge = 28
        if (current.pointerY < box.top + edge) current.scroller.scrollTop -= Math.min((box.top + edge - current.pointerY) / 3, 10)
        if (current.pointerY > box.bottom - edge) current.scroller.scrollTop += Math.min((current.pointerY - box.bottom + edge) / 3, 10)
      }
      update(current)
      frame = requestAnimationFrame(tick)
    }
    const move = (moved: globalThis.PointerEvent) => {
      if (moved.pointerId !== current.pointerId) return
      current.pointerY = moved.clientY
      if (!current.dragging) {
        if (Math.hypot(moved.clientX - event.clientX, moved.clientY - current.startY) < THRESHOLD) return
        current.dragging = true
        element.setPointerCapture(current.pointerId)
        frame = requestAnimationFrame(tick)
      }
      update(current)
    }
    const up = (released: globalThis.PointerEvent) => {
      if (released.pointerId === current.pointerId) finish(released.type === 'pointercancel')
    }
    const key = (pressed: globalThis.KeyboardEvent) => {
      if (pressed.key !== 'Escape' || !current.dragging) return
      pressed.preventDefault()
      pressed.stopPropagation()
      finish(true)
      // The button is still down: the click it ends in is not one either.
      swallowClick.current = true
      window.addEventListener('pointerup', () => window.setTimeout(() => (swallowClick.current = false), 0), { once: true })
    }
    window.addEventListener('pointermove', move)
    window.addEventListener('pointerup', up)
    window.addEventListener('pointercancel', up)
    window.addEventListener('keydown', key, true)
    stopDragging.current = () => {
      cancelAnimationFrame(frame)
      window.removeEventListener('pointermove', move)
      window.removeEventListener('pointerup', up)
      window.removeEventListener('pointercancel', up)
      window.removeEventListener('keydown', key, true)
      stopDragging.current = null
    }
  }

  const styleOf = (index: number, id: string): CSSProperties | undefined => {
    if (!held) return undefined
    if (held.id === id) return { transform: `translateY(${held.distance}px)` }
    const step = (rows[held.source]?.height ?? ROW_HEIGHT) + ROW_SPACING
    if (index > held.source && index <= held.target) return { transform: `translateY(${-step}px)` }
    if (index < held.source && index >= held.target) return { transform: `translateY(${step}px)` }
    return undefined
  }

  return rows.map((row, index) => (
    <div
      key={row.id}
      className={[styles.group, held ? styles.active : '', held?.id === row.id ? styles.held : '', held?.id === row.id && !held.settling ? styles.following : ''].filter(Boolean).join(' ')}
      style={styleOf(index, row.id)}
      onPointerDown={(event) => begin(event, row.id)}
      onClickCapture={(event) => {
        if (!swallowClick.current) return
        event.preventDefault()
        event.stopPropagation()
      }}
    >
      {row.content}
    </div>
  ))
}
