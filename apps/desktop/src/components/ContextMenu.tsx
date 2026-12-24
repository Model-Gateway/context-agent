import { useEffect, useState, type MouseEvent, type ReactNode } from 'react'
import { readText } from '@tauri-apps/plugin-clipboard-manager'
import { copyText } from './clipboard'
import { Menu, type MenuItems } from './Menu'
import { isMac } from './platform'
import styles from './ContextMenu.module.css'

export interface ContextMenuProps {
  /** The lines, or a function that makes them when the menu opens. Of nested areas the innermost one's menu opens. */
  items: MenuItems | (() => MenuItems)
  disabled?: boolean
  /** What reacts to a right-click. */
  children: ReactNode
  'aria-label'?: string
}

type Point = { x: number; y: number }

/** Where the menu opens: at the pointer, or under the focused element for the Menu key and Shift+F10. */
function menuPoint(event: { clientX: number; clientY: number; target: EventTarget | null }): Point {
  if (event.clientX === 0 && event.clientY === 0 && event.target instanceof Element) {
    const rect = event.target.getBoundingClientRect()
    return { x: rect.left, y: rect.bottom }
  }
  return { x: event.clientX, y: event.clientY }
}

type Field = HTMLInputElement | HTMLTextAreaElement

const TEXT_INPUTS = new Set(['text', 'search', 'url', 'email', 'tel', 'password', 'number'])

function textField(target: EventTarget | null): Field | null {
  if (target instanceof HTMLTextAreaElement) return target
  return target instanceof HTMLInputElement && TEXT_INPUTS.has(target.type) ? target : null
}

/** macOS selects the word under a right-click before it asks for the menu; only what was selected before counts. */
let selectedAtPress = ''
if (typeof document !== 'undefined') {
  document.addEventListener(
    'pointerdown',
    (event) => {
      if (event.button === 2 || event.ctrlKey) selectedAtPress = window.getSelection()?.toString() ?? ''
    },
    true,
  )
}

function isOnSelection(event: { clientX: number; clientY: number }): boolean {
  const selection = window.getSelection()
  if (!selection || selection.isCollapsed || selection.rangeCount === 0 || selectedAtPress.trim() === '') return false
  return Array.from(selection.getRangeAt(0).getClientRects()).some(
    (rect) => event.clientX >= rect.left && event.clientX <= rect.right && event.clientY >= rect.top && event.clientY <= rect.bottom,
  )
}

/** Text being edited or selected keeps a menu of its own (`TextMenu`). */
function belongsToText(event: { clientX: number; clientY: number; target: EventTarget | null }): boolean {
  if (textField(event.target) || (event.target instanceof HTMLElement && event.target.isContentEditable)) return true
  return isOnSelection(event)
}

/**
 * `.rightClickMenu { … }`: opens a `Menu` where its children are
 * right-clicked. The wrapper has no box of its own (`display: contents`).
 * With no items nothing opens, here or in what lies around it
 * (`.blocksRightClickMenus()`).
 */
export function ContextMenu({ items, disabled = false, children, ...aria }: ContextMenuProps) {
  const [menu, setMenu] = useState<{ position: Point; items: MenuItems } | null>(null)

  const onContextMenu = (event: MouseEvent<HTMLElement>) => {
    if (disabled || belongsToText(event)) return
    event.preventDefault()
    event.stopPropagation()
    setMenu({ position: menuPoint(event), items: typeof items === 'function' ? items() : items })
  }

  return (
    <>
      <span className={styles.wrapper} onContextMenu={onContextMenu}>
        {children}
      </span>
      {menu ? <Menu open onClose={() => setMenu(null)} items={menu.items} position={menu.position} aria-label={aria['aria-label']} /> : null}
    </>
  )
}

/**
 * The right-click menu of everything without one: Cut, Copy, Paste and Select
 * all for text, nothing elsewhere, so that the web view's own menu (Back,
 * Reload, Print) never shows. Mount it once, beside the main window.
 */
export function TextMenu() {
  const [menu, setMenu] = useState<{ position: Point; items: MenuItems } | null>(null)

  useEffect(() => {
    const onContextMenu = (event: globalThis.MouseEvent) => {
      if (event.defaultPrevented) return
      event.preventDefault()
      const items = textItems(event)
      if (items) setMenu({ position: menuPoint(event), items })
    }
    window.addEventListener('contextmenu', onContextMenu)
    return () => window.removeEventListener('contextmenu', onContextMenu)
  }, [])

  return menu ? <Menu open onClose={() => setMenu(null)} items={menu.items} position={menu.position} aria-label="Text" /> : null
}

function textItems(event: globalThis.MouseEvent): MenuItems | null {
  const mod = isMac ? '⌘' : 'Ctrl+'
  const field = textField(event.target)
  if (!field) {
    const editable = event.target instanceof HTMLElement && event.target.isContentEditable ? event.target.closest<HTMLElement>('[contenteditable="true"]') : null
    const selected = isOnSelection(event) || editable ? (window.getSelection()?.toString() ?? '') : ''
    if (editable) return editItems(mod, selected, () => editable.focus({ preventScroll: true }), true)
    return selected ? [{ label: 'Copy', icon: 'copy', hint: `${mod}C`, onSelect: () => void copyText(selected) }] : null
  }
  if (field.disabled) return null
  // Fields without a text selection (number, email) report null.
  const start = field.selectionStart ?? 0
  const end = field.selectionEnd ?? 0
  const selected = field.type === 'password' ? '' : field.value.slice(start, end)
  return editItems(mod, selected, () => field.focus({ preventScroll: true }), !field.readOnly)
}

/** `execCommand` edits as typing does: undo and the field's input events work. */
function editItems(mod: string, selected: string, focus: () => void, editable: boolean): MenuItems {
  return [
    editable && {
      label: 'Cut',
      icon: 'scissors',
      hint: `${mod}X`,
      disabled: selected === '',
      onSelect: () => {
        void copyText(selected)
        focus()
        document.execCommand('delete')
      },
    },
    { label: 'Copy', icon: 'copy', hint: `${mod}C`, disabled: selected === '', onSelect: () => void copyText(selected) },
    editable && {
      label: 'Paste',
      icon: 'clipboard',
      hint: `${mod}V`,
      onSelect: () => {
        void pasteText().then((text) => {
          if (!text) return
          focus()
          document.execCommand('insertText', false, text)
        })
      },
    },
    { type: 'separator' },
    {
      label: 'Select all',
      hint: `${mod}A`,
      onSelect: () => {
        focus()
        document.execCommand('selectAll')
      },
    },
  ]
}

async function pasteText(): Promise<string> {
  try {
    return await readText()
  } catch {
    // Not running under Tauri: the web clipboard, where the browser allows it.
  }
  try {
    return await navigator.clipboard.readText()
  } catch {
    return ''
  }
}
