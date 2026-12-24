import {
  useCallback,
  useEffect,
  useId,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ButtonHTMLAttributes,
  type CSSProperties,
  type KeyboardEvent,
  type PointerEvent,
  type ReactNode,
  type RefObject,
} from 'react'
import { createPortal } from 'react-dom'
import { Icon, type IconName } from '../theme/icons'
import { MiddleTruncate } from './MiddleTruncate'
import { formatShortcut } from './platform'
import { positionAnchored, positionAtPoint, restoreFocus, useOverlay, type Alignment, type Placement } from './overlays'
import { Tooltip } from './Tooltip'
import styles from './Menu.module.css'

/** One line of a menu: something to do, a divider or a heading. */
export type MenuItem =
  | {
      type?: 'item'
      /** Stable key; the label by default. */
      id?: string
      label: string
      icon?: IconName
      /** The URL of a picture in place of `icon` (another app's icon). */
      image?: string
      /** The icon's colour, when it means something. */
      tint?: string
      /** A few quiet words after the label. They line up in a column when every item has some. */
      note?: string
      /** At the trailing edge, spelled for the platform ("mod+C"). */
      shortcut?: string
      /** At the trailing edge as it is: another name for the action. */
      hint?: string
      /** Drawn in `danger`. */
      destructive?: boolean
      disabled?: boolean
      /** A checkmark at the trailing edge (the current choice). */
      checked?: boolean
      /** The item's tooltip; on a disabled item, why it is off. */
      help?: string
      onSelect: () => void
    }
  | { type: 'separator'; id?: string }
  | { type: 'header'; label: string; id?: string }

/** Lines of a menu; what a condition leaves out may be false, null or undefined. */
export type MenuItems = ReadonlyArray<MenuItem | false | null | undefined>

type Action = Extract<MenuItem, { onSelect: () => void }>

export interface MenuProps {
  open: boolean
  onClose: () => void
  items: MenuItems
  /** Opens beside this control… */
  anchorRef?: RefObject<HTMLElement | null>
  /** …or at this point (viewport coordinates). */
  position?: { x: number; y: number } | null
  /** `above` for controls low in the window; the other side where that fits better. */
  placement?: Placement
  align?: Alignment
  /** At least this wide; 220 by default. */
  minWidth?: number
  'aria-label'?: string
  className?: string
}

interface Box {
  top: number
  left: number
  maxHeight: number
}

const GAP = 6
const MARGIN = 6
const MAX_WIDTH = 460
const MAX_HEIGHT = 520

function isAction(item: MenuItem): item is Action {
  return item.type === undefined || item.type === 'item'
}

function itemKey(item: MenuItem, index: number): string {
  if (item.id) return item.id
  if (item.type === 'separator') return `separator-${index}`
  return `${item.type ?? 'item'}-${item.label}-${index}`
}

/** Conditions around items can leave separators at the ends or in pairs. Nothing to do means no menu. */
function tidyMenu(items: MenuItems): MenuItem[] {
  const result: MenuItem[] = []
  for (const item of items) {
    if (!item) continue
    const last = result.at(-1)
    if (item.type === 'separator' && (!last || last.type === 'separator')) continue
    result.push(item)
  }
  if (result.at(-1)?.type === 'separator') result.pop()
  return result.some(isAction) ? result : []
}

/**
 * The app's drawn menu (Components/Menu.swift): the card and its lines, held
 * open by the caller. `MenuButton`, `MenuPicker` and `ContextMenu` open one
 * by themselves.
 *
 * ↑ ↓ move around the ends, Return and Space choose, a letter jumps to the
 * next line that starts with it, Esc and Tab close, and a shortcut closes the
 * menu and goes on to the window. The current choice is highlighted at first.
 * A press elsewhere only closes the menu, as does resizing or leaving the window.
 */
export function Menu({ open, onClose, items, anchorRef, position, placement = 'below', align = 'start', minWidth = 220, className, ...aria }: MenuProps) {
  const lines = useMemo(() => tidyMenu(items), [items])
  const shown = open && lines.length > 0
  const panelRef = useRef<HTMLDivElement>(null)
  const listRef = useRef<HTMLDivElement>(null)
  const menuId = useId()
  const [box, setBox] = useState<Box | null>(null)
  const [active, setActive] = useState(-1)
  const placed = box !== null

  useOverlay({ open: shown, ref: panelRef, anchors: anchorRef ? [anchorRef] : [], onDismiss: onClose, menu: true })

  const selectable = lines.flatMap((item, index) => (isAction(item) && !item.disabled ? [index] : []))
  const actions = lines.filter(isAction)
  const notesInColumn = actions.every((item) => item.note !== undefined)

  // Nothing to show: say so, or the caller would think it open.
  useEffect(() => {
    if (open && !shown) onClose()
  }, [open, shown, onClose])

  useLayoutEffect(() => {
    const panel = panelRef.current
    const list = listRef.current
    if (!shown || !panel || !list) {
      setBox(null)
      setActive(-1)
      return
    }
    list.style.removeProperty('--label-width')
    if (notesInColumn) {
      const widths = Array.from(list.querySelectorAll(`.${styles.label}`), (label) => label.getBoundingClientRect().width)
      list.style.setProperty('--label-width', `${Math.ceil(Math.max(0, ...widths))}px`)
    }
    const size = { width: panel.offsetWidth, height: Math.min(list.scrollHeight + 2, MAX_HEIGHT) }
    const anchor = anchorRef?.current?.getBoundingClientRect()
    const at = position ? positionAtPoint(position, size, MARGIN) : anchor ? positionAnchored(anchor, size, placement, align, GAP, MARGIN) : { top: MARGIN, left: MARGIN, maxHeight: window.innerHeight - 2 * MARGIN }
    setBox((previous) => (previous && previous.top === at.top && previous.left === at.left && previous.maxHeight === at.maxHeight ? previous : { top: at.top, left: at.left, maxHeight: at.maxHeight }))
  }, [shown, lines, notesInColumn, anchorRef, position, placement, align])

  // The keyboard is the menu's from the moment it stands in its place.
  useLayoutEffect(() => {
    if (!shown || !placed) return
    const panel = panelRef.current
    const previous = document.activeElement instanceof HTMLElement ? document.activeElement : null
    panel?.focus({ preventScroll: true })
    return () => {
      // Unless the chosen action has moved the focus already.
      const current = document.activeElement
      const free = current === null || current === document.body || panel?.contains(current)
      if (free && previous && document.contains(previous)) restoreFocus(previous)
    }
  }, [shown, placed])

  const reveal = useCallback((index: number) => {
    setActive(index)
    listRef.current?.querySelector(`[data-menu-index="${index}"]`)?.scrollIntoView({ block: 'nearest' })
  }, [])

  // The current choice, once the menu is up.
  const current = lines.findIndex((item) => isAction(item) && item.checked === true && !item.disabled)
  const currentRef = useRef(current)
  useLayoutEffect(() => {
    currentRef.current = current
  })
  useLayoutEffect(() => {
    if (shown && placed && currentRef.current >= 0) reveal(currentRef.current)
  }, [shown, placed, reveal])

  const closeRef = useRef(onClose)
  useLayoutEffect(() => {
    closeRef.current = onClose
  })
  useEffect(() => {
    if (!shown) return
    const close = () => closeRef.current()
    // What lies under the menu stays where it is.
    const onWheel = (event: WheelEvent) => {
      if (!(event.target instanceof Node && panelRef.current?.contains(event.target))) event.preventDefault()
    }
    window.addEventListener('resize', close)
    window.addEventListener('blur', close)
    window.addEventListener('wheel', onWheel, { capture: true, passive: false })
    return () => {
      window.removeEventListener('resize', close)
      window.removeEventListener('blur', close)
      window.removeEventListener('wheel', onWheel, true)
    }
  }, [shown])

  const choose = (index: number) => {
    const item = lines[index]
    if (!item || !isAction(item) || item.disabled) return
    onClose()
    item.onSelect()
  }

  const move = (step: 1 | -1) => {
    if (selectable.length === 0) return
    const at = selectable.indexOf(active)
    const next = at < 0 ? (step > 0 ? 0 : selectable.length - 1) : (at + step + selectable.length) % selectable.length
    reveal(selectable[next] ?? -1)
  }

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (['Control', 'Meta', 'Shift', 'Alt'].includes(event.key)) return
    if (event.metaKey || event.ctrlKey) {
      onClose()
      return
    }
    event.preventDefault()
    event.stopPropagation()
    switch (event.key) {
      case 'ArrowDown':
        return move(1)
      case 'ArrowUp':
        return move(-1)
      case 'Home':
        return reveal(selectable[0] ?? -1)
      case 'End':
        return reveal(selectable.at(-1) ?? -1)
      case 'Enter':
      case ' ':
        return choose(active)
      case 'Tab':
      case 'Escape':
        return onClose()
    }
    if (event.key.length !== 1) return
    const letter = event.key.toLowerCase()
    const matches = selectable.filter((index) => {
      const item = lines[index]
      return item !== undefined && isAction(item) && item.label.toLowerCase().startsWith(letter)
    })
    const next = matches.find((index) => index > active) ?? matches[0]
    if (next !== undefined) reveal(next)
  }

  /** Follows real moves of the pointer: lines scrolled under it by the keyboard do not count. */
  const onPointerMove = (event: PointerEvent<HTMLDivElement>) => {
    if (event.movementX === 0 && event.movementY === 0) return
    const row = event.target instanceof Element ? event.target.closest('[data-menu-index]') : null
    const index = row ? Number(row.getAttribute('data-menu-index')) : -1
    setActive(selectable.includes(index) ? index : -1)
  }

  if (!shown) return null

  const style: CSSProperties = {
    top: box?.top ?? 0,
    left: box?.left ?? 0,
    minWidth,
    maxWidth: `min(${Math.max(minWidth, MAX_WIDTH)}px, calc(100vw - ${2 * MARGIN}px))`,
    maxHeight: Math.min(box?.maxHeight ?? MAX_HEIGHT, MAX_HEIGHT),
    visibility: box ? undefined : 'hidden',
  }

  return createPortal(
    <div
      ref={panelRef}
      role="menu"
      aria-label={aria['aria-label'] ?? 'Menu'}
      aria-activedescendant={active >= 0 ? `${menuId}-${active}` : undefined}
      tabIndex={-1}
      className={[styles.menu, className ?? ''].filter(Boolean).join(' ')}
      style={style}
      onKeyDown={onKeyDown}
      onPointerMove={onPointerMove}
      onPointerLeave={() => setActive(-1)}
      // A portal's events also reach the React ancestors of the menu (the row it was opened from).
      onClick={(event) => event.stopPropagation()}
      onDoubleClick={(event) => event.stopPropagation()}
      onPointerDown={(event) => event.stopPropagation()}
      onMouseDown={(event) => event.stopPropagation()}
      onContextMenu={(event) => {
        event.preventDefault()
        event.stopPropagation()
      }}
    >
      <div ref={listRef} className={styles.list}>
        {lines.map((item, index) => {
          const key = itemKey(item, index)
          if (item.type === 'separator') return <div key={key} role="separator" className={styles.separator} />
          if (item.type === 'header') {
            return (
              <div key={key} role="presentation" className={styles.header}>
                {item.label}
              </div>
            )
          }
          const hint = item.shortcut ? formatShortcut(item.shortcut) : item.hint
          return (
            <div
              key={key}
              role={item.checked !== undefined ? 'menuitemradio' : 'menuitem'}
              id={`${menuId}-${index}`}
              data-menu-index={index}
              aria-label={item.note ? `${item.label}: ${item.note}` : item.label}
              aria-disabled={item.disabled || undefined}
              aria-checked={item.checked}
              title={item.help}
              className={[styles.item, index === active ? styles.active : '', item.destructive ? styles.destructive : '', item.disabled ? styles.disabled : ''].filter(Boolean).join(' ')}
              onClick={() => choose(index)}
            >
              {item.image ? (
                <img src={item.image} alt="" className={styles.image} />
              ) : item.icon ? (
                <span className={styles.icon} style={item.tint && !item.destructive ? { color: item.tint } : undefined}>
                  <Icon name={item.icon} size={11.5} />
                </span>
              ) : null}
              <span className={styles.label}>
                <MiddleTruncate text={item.label} natural />
              </span>
              {item.note ? <span className={notesInColumn ? styles.noteInColumn : styles.note}>{item.note}</span> : null}
              <span className={styles.space} />
              {hint ? <span className={styles.hint}>{hint}</span> : null}
              {item.checked ? <Icon name="checkmark" size={11} className={styles.check} /> : null}
            </div>
          )
        })}
      </div>
    </div>,
    document.body,
  )
}

export interface MenuButtonProps extends Omit<ButtonHTMLAttributes<HTMLButtonElement>, 'children' | 'onClick'> {
  /** The lines, or a function that makes them when the menu opens. */
  items: MenuItems | (() => MenuItems)
  /** `above` for controls low in the window. */
  placement?: Placement
  align?: Alignment
  /** At least this wide; 220 by default. */
  minWidth?: number
  /** The button's tooltip. */
  help?: ReactNode
  /** The drawn control; the button itself has no look but fades while pressed. */
  children: ReactNode
}

/** A button that opens a menu under itself, or above where that fits better. */
export function MenuButton({ items, placement, align, minWidth, help, className, children, ...rest }: MenuButtonProps) {
  const ref = useRef<HTMLButtonElement>(null)
  const [lines, setLines] = useState<MenuItems | null>(null)
  const close = useCallback(() => setLines(null), [])
  const button = (
    <button
      ref={ref}
      type="button"
      aria-haspopup="menu"
      aria-expanded={lines !== null}
      {...rest}
      className={[styles.button, className ?? ''].filter(Boolean).join(' ')}
      onClick={() => setLines((open) => (open ? null : typeof items === 'function' ? items() : items))}
    >
      {children}
    </button>
  )
  return (
    <>
      {help ? (
        <Tooltip content={help} disabled={lines !== null}>
          {button}
        </Tooltip>
      ) : (
        button
      )}
      <Menu open={lines !== null} onClose={close} items={lines ?? NO_ITEMS} anchorRef={ref} placement={placement} align={align} minWidth={minWidth} aria-label={rest['aria-label']} />
    </>
  )
}

const NO_ITEMS: MenuItems = []

export interface MenuPickerOption<T> {
  value: T
  label: string
  /** The URL of a 14 px picture. */
  image?: string
}

export interface MenuPickerProps<T> {
  /** What is being picked, for assistive technology. */
  label: string
  value: T
  options: ReadonlyArray<MenuPickerOption<T>>
  onChange: (value: T) => void
  /** Shown while the value is none of the options. */
  placeholder?: string
  /** Lines under the options, after a separator. */
  more?: MenuItems | (() => MenuItems)
  disabled?: boolean
  className?: string
  style?: CSSProperties
}

/** A menu that picks one of a few values, drawn as a control as wide as its container. */
export function MenuPicker<T>({ label, value, options, onChange, placeholder = 'Choose…', more, disabled, className, style }: MenuPickerProps<T>) {
  const current = options.find((option) => option.value === value)
  const title = current?.label ?? placeholder
  return (
    <MenuButton
      aria-label={`${label}, ${title}`}
      disabled={disabled}
      className={[styles.picker, className ?? ''].filter(Boolean).join(' ')}
      style={style}
      items={() => [
        ...options.map((option, index) => ({
          id: `option-${index}`,
          label: option.label,
          image: option.image,
          checked: option.value === value,
          onSelect: () => onChange(option.value),
        })),
        { type: 'separator' },
        ...((typeof more === 'function' ? more() : more) ?? []),
      ]}
    >
      {current?.image ? <img src={current.image} alt="" className={styles.pickerImage} /> : null}
      <MiddleTruncate text={title} className={styles.pickerTitle} />
      <Icon name="chevronDown" size={10} className={styles.pickerChevron} />
    </MenuButton>
  )
}
