import { useCallback, useEffect, useLayoutEffect, useRef, useState, type KeyboardEvent, type RefObject } from 'react'
import { AppButton } from '../../components/AppButton'
import { IconButton } from '../../components/IconButton'
import { registerChangesFind } from '../../state/keys'
import { Icon } from '../../theme/icons'
import styles from './DiffFind.module.css'

/** More matches than this are not counted. */
const MATCH_LIMIT = 5000
const MATCHES = 'changes-match'
const CURRENT = 'changes-current'

interface Match {
  row: Element
  start: number
  end: number
}

export interface DiffFind {
  isOpen: boolean
  query: string
  setQuery: (query: string) => void
  count: number
  cursor: number
  /** Goes on by one match, around the ends. */
  move: (step: 1 | -1) => void
  close: () => void
  inputRef: RefObject<HTMLInputElement | null>
}

/// The find state of the diff page (the text view's find bar in Swift). It
/// searches the page's rows (`data-row`): the paths, line ranges and lines of
/// every card that is not folded. `content` changes when the page does.
export function useDiffFind(scrollerRef: RefObject<HTMLElement | null>, content: unknown): DiffFind {
  const [isOpen, setIsOpen] = useState(false)
  const [query, setQuery] = useState('')
  const [matches, setMatches] = useState<Match[]>([])
  const [cursor, setCursor] = useState(0)
  const inputRef = useRef<HTMLInputElement>(null)
  const stopScroll = useRef<(() => void) | null>(null)

  useEffect(
    () =>
      registerChangesFind(() => {
        setIsOpen(true)
        inputRef.current?.focus()
        inputRef.current?.select()
      }),
    [],
  )

  const go = useCallback(
    (list: readonly Match[], index: number) => {
      const match = list[index]
      const scroller = scrollerRef.current
      setCursor(index)
      if (!match || !scroller) return
      stopScroll.current?.()
      stopScroll.current = reveal(scroller, match)
    },
    [scrollerRef],
  )

  // A new query starts at the first match from the top of the screen; a page
  // that changed under the bar stays where it is.
  const searched = useRef('')
  useLayoutEffect(() => {
    const scroller = scrollerRef.current
    const found = isOpen && scroller ? findMatches(scroller, query) : []
    setMatches(found)
    if (searched.current !== query && scroller) go(found, firstFrom(found, scroller.getBoundingClientRect().top))
    else setCursor((index) => Math.max(0, Math.min(index, found.length - 1)))
    searched.current = query
  }, [scrollerRef, isOpen, query, content, go])

  useEffect(() => {
    if (matches.length === 0 || !('highlights' in CSS)) return
    const current = matches[cursor]
    CSS.highlights.set(MATCHES, new Highlight(...matches.map(textRange)))
    if (current) {
      const highlight = new Highlight(textRange(current))
      highlight.priority = 1
      CSS.highlights.set(CURRENT, highlight)
    }
    return () => {
      CSS.highlights.delete(MATCHES)
      CSS.highlights.delete(CURRENT)
    }
  }, [matches, cursor])

  useEffect(() => () => stopScroll.current?.(), [])

  return {
    isOpen,
    query,
    setQuery,
    count: matches.length,
    cursor,
    move: (step) => {
      if (matches.length > 0) go(matches, (cursor + step + matches.length) % matches.length)
    },
    close: () => {
      setIsOpen(false)
      scrollerRef.current?.focus({ preventScroll: true })
    },
    inputRef,
  }
}

function findMatches(scroller: Element, query: string): Match[] {
  const matches: Match[] = []
  if (query.length === 0) return matches
  const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'gi')
  for (const row of scroller.querySelectorAll('[data-row]')) {
    for (const match of row.textContent.matchAll(pattern)) {
      matches.push({ row, start: match.index, end: match.index + match[0].length })
      if (matches.length === MATCH_LIMIT) return matches
    }
  }
  return matches
}

function firstFrom(matches: readonly Match[], top: number): number {
  let low = 0
  let high = matches.length
  while (low < high) {
    const mid = (low + high) >> 1
    if ((matches[mid]?.row.getBoundingClientRect().bottom ?? 0) <= top) low = mid + 1
    else high = mid
  }
  return low < matches.length ? low : 0
}

/** The text node of `row` at `offset` characters, and the offset in it: a path is in two. */
function textPosition(row: Element, offset: number): [Node, number] {
  const walker = document.createTreeWalker(row, NodeFilter.SHOW_TEXT)
  let rest = offset
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const length = node.nodeValue?.length ?? 0
    if (rest <= length) return [node, rest]
    rest -= length
  }
  return [row, 0]
}

function textRange({ row, start, end }: Match): StaticRange {
  const [startContainer, startOffset] = textPosition(row, start)
  const [endContainer, endOffset] = textPosition(row, end)
  return new StaticRange({ startContainer, startOffset, endContainer, endOffset })
}

/** Frames in which a block that comes on screen gets its real height, and the match its real place. */
const REVEAL_FRAMES = 8

/** Scrolls a match that is out of sight to the upper third of the page. */
function reveal(scroller: HTMLElement, match: Match): () => void {
  let frame = 0
  let left = REVEAL_FRAMES
  const step = () => {
    const box = match.row.getBoundingClientRect()
    const page = scroller.getBoundingClientRect()
    if (match.row.isConnected && (box.top < page.top || box.bottom > page.bottom)) scroller.scrollTop += box.top - page.top - page.height / 3
    left -= 1
    if (left > 0) frame = requestAnimationFrame(step)
  }
  step()
  return () => cancelAnimationFrame(frame)
}

export function DiffFindBar({ find }: { find: DiffFind }) {
  const { inputRef } = find
  useEffect(() => {
    inputRef.current?.focus()
    inputRef.current?.select()
  }, [inputRef])

  const onKeyDown = (event: KeyboardEvent<HTMLInputElement>) => {
    if (event.nativeEvent.isComposing) return
    if (event.key === 'Enter' && !event.metaKey && !event.ctrlKey) {
      event.preventDefault()
      find.move(event.shiftKey ? -1 : 1)
    } else if (event.key === 'Escape') {
      event.preventDefault()
      event.stopPropagation()
      find.close()
    }
  }

  const total = `${find.count.toLocaleString('en-US')}${find.count === MATCH_LIMIT ? '+' : ''}`
  const label = find.query.length === 0 ? '' : find.count === 0 ? 'No matches' : `${(find.cursor + 1).toLocaleString('en-US')} of ${total}`
  return (
    <div className={styles.bar} role="search">
      <div className={styles.field}>
        <Icon name="search" size={12} />
        <input
          ref={inputRef}
          value={find.query}
          placeholder="Find"
          aria-label="Find in changes"
          spellCheck={false}
          autoComplete="off"
          onChange={(event) => find.setQuery(event.target.value)}
          onKeyDown={onKeyDown}
        />
        <span className={styles.count} aria-live="polite">
          {label}
        </span>
      </div>
      <IconButton icon="chevronUp" label="Previous match" size={12} disabled={find.count === 0} onClick={() => find.move(-1)} />
      <IconButton icon="chevronDown" label="Next match" size={12} disabled={find.count === 0} onClick={() => find.move(1)} />
      <AppButton height={26} onClick={find.close}>
        Done
      </AppButton>
    </div>
  )
}
