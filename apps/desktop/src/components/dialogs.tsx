import { useEffect, useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react'
import { createRoot, type Root } from 'react-dom/client'
import { AppButton } from './AppButton'
import { CopyButton } from './CopyButton'
import { Sheet } from './Sheet'
import styles from './dialogs.module.css'

/**
 * The app's questions (Components/ConfirmDialog.swift) as promises, drawn in
 * a root of their own under `document.body` so that any code (stores, views)
 * can ask without mounting a host. `ConfirmDialog` is the same as a component.
 */

export interface DialogButton {
  label: string
  destructive?: boolean
}

export interface ConfirmDialogProps {
  open: boolean
  title: string
  message?: string
  /** Cancel comes by itself. The last button is the main one: Return presses it, unless it is destructive. */
  buttons: readonly DialogButton[]
  cancelLabel?: string
  /** A button was pressed: its index, or null for Cancel and Esc. */
  onAnswer: (index: number | null) => void
}

/** Asks before doing something, in the app's own style. */
export function ConfirmDialog({ open, title, message, buttons, cancelLabel = 'Cancel', onAnswer }: ConfirmDialogProps) {
  const rowRef = useRef<HTMLDivElement>(null)
  // Side by side, or stacked where the names are long.
  const [stacked, setStacked] = useState(false)
  useLayoutEffect(() => {
    const row = rowRef.current
    if (open && row && !stacked) setStacked(row.scrollWidth > row.clientWidth)
  }, [open, stacked])

  const main = buttons.length - 1
  const answers = buttons.map((button, index) => (
    <AppButton key={index} kind={button.destructive ? 'destructive' : index === main ? 'primary' : 'outline'} block={stacked} onClick={() => onAnswer(index)}>
      {button.label}
    </AppButton>
  ))
  const cancel = (
    <AppButton key="cancel" block={stacked} onClick={() => onAnswer(null)}>
      {cancelLabel}
    </AppButton>
  )
  return (
    <Sheet
      open={open}
      onClose={() => onAnswer(null)}
      onReturn={buttons[main]?.destructive ? undefined : () => onAnswer(main)}
      title={title}
      width={400}
      initialFocus="sheet"
      style={{ paddingBottom: 16 }}
    >
      {message ? <p className={styles.message}>{message}</p> : null}
      <div ref={rowRef} className={stacked ? styles.stack : styles.row}>
        {stacked ? [...answers.reverse(), cancel] : [cancel, ...answers]}
      </div>
    </Sheet>
  )
}

export interface ConfirmOptions {
  title: string
  message?: string
  /** The main button; "OK" by default. */
  confirmLabel?: string
  /** "Cancel" by default. */
  cancelLabel?: string
  /** What the main button does cannot be undone (delete, discard, remove). */
  destructive?: boolean
}

export interface ChooseOptions<T> {
  title: string
  message?: string
  cancelLabel?: string
  /** The last one is the main button. */
  buttons: ReadonlyArray<DialogButton & { value: T }>
}

export interface AlertOptions {
  title: string
  message?: string
  /** Longer text (a stderr tail, an RPC message) in a monospace box with a Copy button. */
  details?: string
  /** "OK" by default. */
  okLabel?: string
}

type Request =
  | { kind: 'question'; id: number; options: Omit<ConfirmDialogProps, 'open' | 'onAnswer'>; resolve: (index: number | null) => void }
  | { kind: 'alert'; id: number; options: AlertOptions; resolve: () => void }

let queue: Request[] = []
let nextId = 1
const listeners = new Set<() => void>()
let root: Root | null = null

function emit() {
  listeners.forEach((listener) => listener())
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener)
  return () => listeners.delete(listener)
}

function snapshot(): Request[] {
  return queue
}

function ensureRoot() {
  if (root || typeof document === 'undefined') return
  const container = document.createElement('div')
  container.setAttribute('data-ctx-dialogs', '')
  document.body.appendChild(container)
  root = createRoot(container)
  root.render(<DialogHost />)
}

function enqueue(request: Request) {
  queue = [...queue, request]
  ensureRoot()
  emit()
}

function finish(id: number) {
  queue = queue.filter((request) => request.id !== id)
  emit()
}

/** Asks one question; resolves true for the main button. */
export async function confirm({ title, message, confirmLabel = 'OK', cancelLabel, destructive }: ConfirmOptions): Promise<boolean> {
  return (await choose({ title, message, cancelLabel, buttons: [{ label: confirmLabel, destructive, value: true }] })) === true
}

/** Asks with several answers ("Don’t save" · "Save"); resolves with the pressed button's value, or null for Cancel. */
export function choose<T>({ title, message, cancelLabel, buttons }: ChooseOptions<T>): Promise<T | null> {
  return new Promise((resolve) =>
    enqueue({
      kind: 'question',
      id: nextId++,
      options: { title, message, cancelLabel, buttons },
      resolve: (index) => resolve(index === null ? null : (buttons[index]?.value ?? null)),
    }),
  )
}

/** Shows a message (toast "Details", errors) with an OK button; resolves when dismissed. */
export function showAlert(options: AlertOptions): Promise<void> {
  return new Promise((resolve) => enqueue({ kind: 'alert', id: nextId++, options, resolve }))
}

/** How long an answered dialog stays mounted while its sheet goes (a little over Sheet's own leave). */
const LEAVE_MS = 160

function DialogHost() {
  const requests = useSyncExternalStore(subscribe, snapshot, snapshot)
  const current = requests[0]
  // The dialog just answered stays mounted, closed, while its sheet leaves.
  const [leaving, setLeaving] = useState<Request | null>(null)
  const [last, setLast] = useState<Request | undefined>(current)
  if (last !== current) {
    setLast(current)
    if (last) setLeaving(last)
  }
  useEffect(() => {
    if (!leaving) return
    const timer = window.setTimeout(() => setLeaving(null), LEAVE_MS)
    return () => window.clearTimeout(timer)
  }, [leaving])
  // One keyed list, so the answered dialog keeps its Sheet instance (and
  // plays its leave) when it moves out of the current slot.
  const shown = [leaving !== current ? leaving : null, current ?? null].filter((request): request is Request => request !== null)
  return (
    <>
      {shown.map((request) => {
        const open = request === current
        if (request.kind === 'alert') return <AlertSheet key={request.id} request={request} open={open} />
        return (
          <ConfirmDialog
            key={request.id}
            {...request.options}
            open={open}
            onAnswer={(index) => {
              finish(request.id)
              request.resolve(index)
            }}
          />
        )
      })}
    </>
  )
}

function AlertSheet({ request, open }: { request: Extract<Request, { kind: 'alert' }>; open: boolean }) {
  const { title, message, details, okLabel = 'OK' } = request.options
  const settle = () => {
    finish(request.id)
    request.resolve()
  }
  return (
    <Sheet
      open={open}
      onClose={settle}
      onReturn={settle}
      title={title}
      width={details ? 520 : 400}
      initialFocus="sheet"
      footer={
        <>
          {details ? <CopyButton text={details} label="Copy details" /> : null}
          <AppButton kind="primary" onClick={settle}>
            {okLabel}
          </AppButton>
        </>
      }
    >
      {message ? <p className={styles.message}>{message}</p> : null}
      {details ? <pre className={`${styles.details} selectable`}>{details}</pre> : null}
    </Sheet>
  )
}
