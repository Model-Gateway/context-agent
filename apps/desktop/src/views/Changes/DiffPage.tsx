import { memo, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type ClipboardEvent, type CSSProperties, type KeyboardEvent, type ReactNode } from 'react'
import { isModKey } from '../../components/platform'
import { prefersReducedMotion } from '../../components/overlays'
import { changeCardId, type ChangeCard, type ChangeScrollRequest } from '../../models/changeCard'
import type { DiffFile } from '../../models/parsedDiff'
import { diffPageBodies, diffRows, keepEqualCards, type CardBody, type DiffRow } from './diffDocument'
import { DiffFindBar, useDiffFind } from './DiffFind'
import { NearContext, useNearObserver } from './measure'
import styles from './DiffPage.module.css'

// Port of apps/macos/ContextAgent/Views/Changes/DiffPage.swift: every changed
// file's diff on one scrolling page, a card per file. A line is one element
// (its numbers and marker are generated content, so they are neither selected
// nor copied); the lines come in blocks that the browser lays out only near
// the screen (`content-visibility`), but all of them are in the page, for the
// selection and the find bar. Long lines wrap, so nothing scrolls sideways.

const LINES_PER_BLOCK = 80
const LINE_HEIGHT = 20
/** Between the top of the page and a card it scrolls to. */
const SCROLL_MARGIN = 12

export interface DiffPageProps {
  cards: readonly ChangeCard[]
  scrollRequest: ChangeScrollRequest | null
  /** "Show changes" on a card that was not loaded. */
  onLoad: (card: ChangeCard) => void
  /** Must stay the same function: the cards are drawn again when it changes. */
  header: (card: ChangeCard, collapsed: boolean, onToggle: () => void) => ReactNode
}

interface PageState {
  source: readonly ChangeCard[]
  cards: ChangeCard[]
  collapsed: ReadonlySet<string>
  shown: ReadonlySet<string>
}

/** A ticked file is another card: it stays folded or unfolded. */
function followCards(ids: ReadonlySet<string>, old: readonly ChangeCard[], next: ReadonlySet<string>): ReadonlySet<string> {
  const gone = old.filter((card) => ids.has(card.id) && !next.has(card.id))
  if (gone.length === 0) return ids
  const result = new Set(ids)
  for (const card of gone) {
    result.delete(card.id)
    const other = changeCardId(card.path, !card.staged)
    if (next.has(other)) result.add(other)
  }
  return result
}

export function DiffPage({ cards: source, scrollRequest, onLoad, header }: DiffPageProps) {
  const [state, setState] = useState<PageState>(() => ({ source, cards: [...source], collapsed: new Set(), shown: new Set() }))
  if (state.source !== source) {
    const ids = new Set(source.map((card) => card.id))
    setState({
      source,
      cards: keepEqualCards(state.cards, source),
      collapsed: followCards(state.collapsed, state.cards, ids),
      shown: followCards(state.shown, state.cards, ids),
    })
  }
  const { cards, collapsed, shown } = state
  const { bodies, maxNumber } = useMemo(() => diffPageBodies(cards, collapsed, shown), [cards, collapsed, shown])
  const digits = String(maxNumber).length

  const scrollerRef = useRef<HTMLDivElement>(null)
  const watch = useNearObserver(scrollerRef)
  const find = useDiffFind(scrollerRef, bodies)
  useScrollRequest(scrollerRef, scrollRequest, cards, (id) =>
    setState((current) => {
      if (!current.collapsed.has(id)) return current
      const next = new Set(current.collapsed)
      next.delete(id)
      return { ...current, collapsed: next }
    }),
  )

  const onToggle = useCallback((id: string) => {
    setState((current) => {
      const next = new Set(current.collapsed)
      if (!next.delete(id)) next.add(id)
      return { ...current, collapsed: next }
    })
  }, [])
  const onShow = useCallback(
    (card: ChangeCard) => {
      setState((current) => ({ ...current, shown: new Set(current.shown).add(card.id) }))
      if (card.content.kind === 'notLoaded') onLoad(card)
    },
    [onLoad],
  )

  const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
    if (!isModKey(event) || event.shiftKey || event.altKey || event.key.toLowerCase() !== 'a') return
    event.preventDefault()
    window.getSelection()?.selectAllChildren(event.currentTarget)
  }

  return (
    <div className={styles.container}>
      {find.isOpen ? <DiffFindBar find={find} /> : null}
      <div ref={scrollerRef} className={styles.scroller} tabIndex={0} role="region" aria-label="Changes" onKeyDown={onKeyDown} onCopy={copyRows}>
        <div className={styles.page} style={{ '--digits': digits } as CSSProperties}>
          <NearContext value={watch}>
            {cards.map((card, index) => (
              <Card key={card.id} card={card} body={bodies[index] ?? COLLAPSED} digits={digits} header={header} onToggle={onToggle} onShow={onShow} />
            ))}
          </NearContext>
        </div>
      </div>
    </div>
  )
}

const COLLAPSED: CardBody = { kind: 'collapsed' }

/** The selected lines as text, each file under its path. Within one line the browser's own copy is right. */
function copyRows(event: ClipboardEvent<HTMLDivElement>): void {
  const selection = window.getSelection()
  if (!selection || selection.rangeCount === 0) return
  const rows = selection.getRangeAt(0).cloneContents().querySelectorAll<HTMLElement>('[data-row]')
  if (rows.length < 2) return
  event.preventDefault()
  event.clipboardData.setData('text/plain', Array.from(rows, (row) => row.textContent).join('\n'))
}

// MARK: - Scrolling

/// Brings the wanted file's card to the top, once it is there: the request
/// may come before its diff. The first request of a page does not animate.
function useScrollRequest(scrollerRef: { readonly current: HTMLDivElement | null }, request: ChangeScrollRequest | null, cards: readonly ChangeCard[], unfold: (id: string) => void): void {
  const handled = useRef(0)
  const stop = useRef<(() => void) | null>(null)
  const unfoldRef = useRef(unfold)
  useLayoutEffect(() => {
    unfoldRef.current = unfold
  })
  useEffect(() => {
    const scroller = scrollerRef.current
    if (!scroller || !request || request.token === handled.current) return
    const exact = changeCardId(request.path, request.staged)
    const card = cards.find((candidate) => candidate.id === exact) ?? cards.find((candidate) => candidate.path === request.path)
    if (!card) return
    const animated = handled.current !== 0 && !prefersReducedMotion()
    handled.current = request.token
    unfoldRef.current(card.id)
    stop.current?.()
    stop.current = scrollToElement(scroller, () => scroller.querySelector(`[data-card="${CSS.escape(card.id)}"]`), SCROLL_MARGIN, animated)
  }, [scrollerRef, request, cards])
  useEffect(() => () => stop.current?.(), [])
}

const SCROLL_MS = 200
/** Frames after the scroll in which the blocks that came on screen get their real heights. */
const SETTLE_FRAMES = 8

/// Scrolls until `element` is `margin` under the top. Blocks that were never on
/// screen only have an estimated height, so the way is measured on every frame.
function scrollToElement(scroller: HTMLElement, element: () => Element | null, margin: number, animated: boolean): () => void {
  const from = scroller.scrollTop
  const start = performance.now()
  let settled = 0
  let frame = 0
  const stop = () => {
    cancelAnimationFrame(frame)
    scroller.removeEventListener('wheel', stop)
    scroller.removeEventListener('pointerdown', stop)
  }
  const step = () => {
    const target = element()
    if (!target) return stop()
    const top = scroller.scrollTop + target.getBoundingClientRect().top - scroller.getBoundingClientRect().top - margin
    const to = Math.max(0, Math.min(top, scroller.scrollHeight - scroller.clientHeight))
    const progress = animated ? Math.min(1, (performance.now() - start) / SCROLL_MS) : 1
    const eased = 1 - (1 - progress) ** 3
    scroller.scrollTop = from + (to - from) * eased
    if (progress === 1) settled += 1
    if (settled > SETTLE_FRAMES) stop()
    else frame = requestAnimationFrame(step)
  }
  scroller.addEventListener('wheel', stop, { passive: true })
  scroller.addEventListener('pointerdown', stop)
  step()
  return stop
}

// MARK: - Cards

interface CardProps {
  card: ChangeCard
  body: CardBody
  digits: number
  header: DiffPageProps['header']
  onToggle: (id: string) => void
  onShow: (card: ChangeCard) => void
}

function isSameBody(a: CardBody, b: CardBody): boolean {
  if (a.kind === 'lines') return b.kind === 'lines' && a.file === b.file
  if (a.kind === 'collapsed') return b.kind === 'collapsed'
  return a.kind === b.kind && a.text === b.text
}

const Card = memo(
  function Card({ card, body, digits, header, onToggle, onShow }: CardProps) {
    return (
      <section className={styles.card} data-card={card.id} aria-label={card.path}>
        <div className={[styles.header, body.kind === 'collapsed' ? '' : styles.open].filter(Boolean).join(' ')}>{header(card, body.kind === 'collapsed', () => onToggle(card.id))}</div>
        {body.kind === 'note' ? (
          <div className={styles.note} data-row="">
            {body.text}
          </div>
        ) : null}
        {body.kind === 'show' ? (
          <button type="button" className={`${styles.note} ${styles.show}`} data-row="" onClick={() => onShow(card)}>
            {body.text}
          </button>
        ) : null}
        {body.kind === 'lines' ? <Lines file={body.file} path={card.path} digits={digits} /> : null}
      </section>
    )
  },
  (a, b) => a.card === b.card && a.digits === b.digits && a.header === b.header && a.onToggle === b.onToggle && a.onShow === b.onShow && isSameBody(a.body, b.body),
)

const Lines = memo(function Lines({ file, path, digits }: { file: DiffFile; path: string; digits: number }) {
  const blocks = useMemo(() => {
    const rows = diffRows(file, path)
    const result: DiffRow[][] = []
    for (let start = 0; start < rows.length; start += LINES_PER_BLOCK) result.push(rows.slice(start, start + LINES_PER_BLOCK))
    return result
  }, [file, path])
  return (
    <>
      {blocks.map((rows, index) => (
        <div key={index} className={styles.block} style={{ containIntrinsicBlockSize: `auto ${rows.length * LINE_HEIGHT}px` }}>
          {rows.map((row, at) => {
            if (row.kind === 'hunk') {
              return (
                <div key={at} className={styles.hunk} data-row="">
                  {row.text}
                </div>
              )
            }
            const old = String(row.oldNumber ?? '').padStart(digits)
            const now = String(row.newNumber ?? '').padStart(digits)
            return (
              // The tab stop puts the second number in its column.
              <div key={at} className={LINE_CLASS[row.kind]} data-row="" data-numbers={`${old}\t${now}`} data-number={row.newNumber === null ? old : now}>
                {row.text}
              </div>
            )
          })}
        </div>
      ))}
      {file.isTruncated ? (
        <div className={styles.note} data-row="">
          The rest of this file is too long to show here.
        </div>
      ) : (
        <div className={styles.end} />
      )}
    </>
  )
})

const LINE_CLASS: Record<Exclude<DiffRow['kind'], 'hunk'>, string> = {
  context: styles.line ?? '',
  addition: `${styles.line} ${styles.addition}`,
  deletion: `${styles.line} ${styles.deletion}`,
  noNewline: `${styles.line} ${styles.noNewline}`,
}
