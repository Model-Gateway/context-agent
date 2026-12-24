import { StateEffect, StateField, type EditorState, type Extension } from '@codemirror/state'
import { ViewPlugin, type EditorView, type ViewUpdate } from '@codemirror/view'
import { memo } from 'react'
import { createPortal } from 'react-dom'
import { Tooltip } from '../../components/Tooltip'
import { describeLineChange, lineChangeKind, lineChangeSummary, type LineChange, type TextLines } from '../../models/lineDiff'
import styles from './changeMarks.module.css'

// The marks of EditorGutter.swift, beside the line numbers: a bar for the
// lines that differ from the last commit (green: added, blue: edited), a red
// wedge where lines were deleted. A view plugin works out where they are;
// React draws them into its layer, for their tooltips.

/** One mark on screen, in the layer's coordinates. */
export interface ChangeMark {
  change: LineChange
  top: number
  height: number
}

export interface ChangeMarkSnapshot {
  layer: HTMLElement
  marks: readonly ChangeMark[]
}

const setChanges = StateEffect.define<readonly LineChange[]>()

const changesField = StateField.define<readonly LineChange[]>({
  create: () => [],
  update: (value, tr) => tr.effects.reduce((current, effect) => (effect.is(setChanges) ? effect.value : current), value),
})

/** Shows `changes` in the gutter. */
export function showChanges(view: EditorView, changes: readonly LineChange[]): void {
  if (view.state.field(changesField, false) !== changes) view.dispatch({ effects: setChanges.of(changes) })
}

/** Half of the area around a seam that answers to the pointer. */
const SEAM_REACH = 6

/** Keeps the marks in view placed and hands them to `publish`. */
export function changeMarks(publish: (snapshot: ChangeMarkSnapshot | null) => void): Extension {
  const plugin = ViewPlugin.fromClass(
    class {
      private readonly layer = document.createElement('div')
      private marks: readonly ChangeMark[] = []

      constructor(private readonly view: EditorView) {
        this.layer.className = styles.layer ?? ''
        view.scrollDOM.insertBefore(this.layer, view.scrollDOM.firstChild)
        this.place()
      }

      update(update: ViewUpdate) {
        const changed = update.state.field(changesField) !== update.startState.field(changesField, false)
        if (changed || (this.marks.length > 0 && update.geometryChanged) || update.viewportChanged) this.place()
      }

      destroy() {
        this.layer.remove()
        publish(null)
      }

      private place() {
        this.view.requestMeasure({
          key: this,
          read: () => visibleMarks(this.view),
          write: (marks) => {
            if (marks.length === 0 && this.marks.length === 0) return
            this.marks = marks
            publish({ layer: this.layer, marks })
          },
        })
      }
    },
  )
  return [changesField, plugin]
}

function visibleMarks(view: EditorView): ChangeMark[] {
  const { state, viewport } = view
  const lines = state.doc.lines
  const first = state.doc.lineAt(viewport.from).number - 1
  const last = state.doc.lineAt(viewport.to).number - 1
  const inset = view.documentPadding.top
  /** The upper edge of a line counted from 0; past the last one, its lower edge. */
  const top = (line: number) => {
    const block = view.lineBlockAt(state.doc.line(Math.min(line, lines - 1) + 1).from)
    return inset + (line < lines ? block.top : block.bottom)
  }
  const marks: ChangeMark[] = []
  for (const change of changesOf(state)) {
    const { start, end } = change.lines
    if (end < first || start > last + 1 || start > lines) continue
    if (lineChangeKind(change) === 'deleted') {
      marks.push({ change, top: top(start) - SEAM_REACH, height: 2 * SEAM_REACH })
      continue
    }
    // The part on screen is enough, and quick to find in a long one.
    const from = top(Math.max(start, first - 1))
    marks.push({ change, top: from, height: top(Math.min(end, last + 2)) - from })
  }
  return marks
}

function changesOf(state: EditorState): readonly LineChange[] {
  return state.field(changesField)
}

interface ChangeMarksLayerProps {
  snapshot: ChangeMarkSnapshot
  committed: TextLines | null
  onOpen: (change: LineChange, point: { x: number; y: number }) => void
}

/** The marks as buttons that open their menu. */
export const ChangeMarksLayer = memo(function ChangeMarksLayer({ snapshot, committed, onOpen }: ChangeMarksLayerProps) {
  return createPortal(
    snapshot.marks.map(({ change, top, height }) => {
      const kind = lineChangeKind(change)
      return (
        <Tooltip
          key={`${kind}:${change.lines.start}:${change.committed.start}`}
          content={<span className={styles.description}>{describeLineChange(change, committed)}</span>}
        >
          <button
            type="button"
            tabIndex={-1}
            className={`${styles.mark} ${styles[kind]}`}
            style={{ top, height }}
            aria-label={lineChangeSummary(change)}
            aria-haspopup="menu"
            // The text keeps the keyboard.
            onMouseDown={(event) => event.preventDefault()}
            onClick={(event) => {
              const rect = event.currentTarget.getBoundingClientRect()
              const pressed = event.detail > 0
              onOpen(change, { x: pressed ? event.clientX : rect.left + rect.width / 2, y: pressed ? event.clientY : rect.top + rect.height / 2 })
            }}
          />
        </Tooltip>
      )
    }),
    snapshot.layer,
  )
})
