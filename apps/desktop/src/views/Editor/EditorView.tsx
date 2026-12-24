import { memo, useCallback, useEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import type { SymbolInfo } from '../../backend/types'
import { AppButton } from '../../components/AppButton'
import { BrailleSpinner, useReducedMotion } from '../../components/BrailleSpinner'
import { ContextMenu } from '../../components/ContextMenu'
import { EmptyPlaceholder } from '../../components/EmptyPlaceholder'
import type { MenuItem } from '../../components/Menu'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { formatShortcut } from '../../components/platform'
import { Tooltip } from '../../components/Tooltip'
import { byteCount } from '../../models/attachments'
import { fileType, Icon, type IconName } from '../../theme/icons'
import { useApp, useProjectValue } from '../../state/app'
import {
  closeDocument,
  closeDocuments,
  documentFilePath,
  editors,
  enclosingSymbol,
  load,
  refreshCleanDocuments,
  save,
  showFilesTab,
  useDocumentValue,
  useEditorWorkspace,
  type EditorDocument,
  type EditorWorkspace,
} from '../../state/editor'
import type { ProjectState } from '../../state/project'
import { projectById } from '../../state/selectors'
import { CodeEditor, preloadLanguage } from './CodeEditor'
import { BinaryDocumentView, ImageDocumentView, PDFDocumentView } from './MediaViews'
import styles from './EditorView.module.css'

// Port of apps/macos/ContextAgent/Views/Editor/EditorView.swift.

/**
 * `EditorView` (Views/Editor/EditorView.swift): the selected project's open
 * documents as a tab strip over the selected one's `CodeEditor`, with the
 * path and the symbol around the cursor between them. Images and PDFs get
 * viewers instead of the text view. The status bar is EditorModeView's.
 */
export function EditorView() {
  // The project object only (its version bumps on every chat event).
  const project = useApp((state) => projectById(state, state.selectedProjectId))
  if (!project) {
    return (
      <div className={styles.root}>
        <EmptyPlaceholder icon="folder" title="No project open" subtitle="Open a project to edit its files." />
      </div>
    )
  }
  return <EditorPane key={project.id} project={project} />
}

/** `EditorPane`: the empty state or the strip and the selected document. */
function EditorPane({ project }: { project: ProjectState }) {
  const workspace = editors(project)
  const snapshot = useEditorWorkspace(workspace)
  const gitStatus = useProjectValue(project, (p) => p.gitStatus, null)
  const lastStatus = useRef<string | null>(null)

  // `.onChange(of: project.gitStatus)`: the agent (or a checkout) changed
  // files: clean documents follow the disk.
  // Also once when the tab appears: the Editor is not mounted while another
  // tab shows, so an edit the agent made meanwhile is caught up here (only
  // documents whose file hash changed are re-read).
  useEffect(() => {
    const json = JSON.stringify(gitStatus)
    if (json === lastStatus.current) return
    lastStatus.current = json
    refreshCleanDocuments(project)
  }, [gitStatus, project])

  const documents = snapshot?.documents ?? []
  const selected = snapshot?.selected ?? null

  return (
    <div className={styles.root} role="group" aria-label="Editor">
      {documents.length === 0 ? (
        <NoFileOpen />
      ) : (
        <>
          <EditorTabStrip project={project} workspace={workspace} documents={documents} selectedPath={snapshot?.selectedPath ?? null} />
          {selected ? <DocumentPane key={selected.path} project={project} document={selected} /> : null}
        </>
      )}
    </div>
  )
}

function NoFileOpen() {
  const filesShown = useApp((state) => state.editorPanel === 'files')
  const shortcut = formatShortcut('mod+shift+F')
  return (
    <EmptyPlaceholder
      icon="editor"
      title="No file open"
      subtitle={`${filesShown ? 'Pick a file on the left' : 'Pick one of the project’s files'}, or press ${shortcut} to search in all of them.`}
      actionTitle={filesShown ? undefined : 'Show files'}
      onAction={showFilesTab}
    />
  )
}

// MARK: - Tab strip

interface EditorTabStripProps {
  project: ProjectState
  workspace: EditorWorkspace
  documents: readonly EditorDocument[]
  selectedPath: string | null
}

/** `EditorTabStrip`: the open documents in a horizontally scrolling row, hairline below. */
function EditorTabStrip({ project, workspace, documents, selectedPath }: EditorTabStripProps) {
  const stripRef = useRef<HTMLDivElement>(null)
  const reduceMotion = useReducedMotion()
  const documentsRef = useRef(documents)
  documentsRef.current = documents
  const previousSelection = useRef(selectedPath)

  // `.onChange(of: workspace.selectedPath)`: scroll the chip into view (0.2 s ease-out).
  useEffect(() => {
    if (previousSelection.current === selectedPath) return
    previousSelection.current = selectedPath
    if (selectedPath === null) return
    const chip = stripRef.current?.querySelector<HTMLElement>(`[data-path="${CSS.escape(selectedPath)}"]`)
    chip?.scrollIntoView({ behavior: reduceMotion ? 'auto' : 'smooth', block: 'nearest', inline: 'nearest' })
  }, [selectedPath, reduceMotion])

  // The strip narrows (the inspector opens, the window shrinks): keep the
  // selected chip in view rather than leaving it scrolled off the end.
  const selectedRef = useRef(selectedPath)
  selectedRef.current = selectedPath
  useEffect(() => {
    const strip = stripRef.current
    if (!strip) return
    let width = strip.clientWidth
    const observer = new ResizeObserver(() => {
      if (strip.clientWidth >= width) {
        width = strip.clientWidth
        return
      }
      width = strip.clientWidth
      const path = selectedRef.current
      if (path === null) return
      const chip = strip.querySelector<HTMLElement>(`[data-path="${CSS.escape(path)}"]`)
      if (!chip) return
      const bounds = strip.getBoundingClientRect()
      const box = chip.getBoundingClientRect()
      if (box.left < bounds.left) strip.scrollLeft -= bounds.left - box.left
      else if (box.right > bounds.right) strip.scrollLeft += box.right - bounds.right
    })
    observer.observe(strip)
    return () => observer.disconnect()
  }, [])

  const select = useCallback((document: EditorDocument) => workspace.select(document.path), [workspace])
  const close = useCallback((document: EditorDocument) => void closeDocument(document, project), [project])
  const closeOthers = useCallback(
    (document: EditorDocument) => {
      const others = documentsRef.current.filter((candidate) => candidate.path !== document.path)
      void closeDocuments(others, document, project)
    },
    [project],
  )
  const closeToTheRight = useCallback(
    (document: EditorDocument) => {
      const list = documentsRef.current
      const index = list.findIndex((candidate) => candidate.path === document.path)
      void closeDocuments(list.slice(index + 1), document, project)
    },
    [project],
  )

  return (
    <div ref={stripRef} className={styles.strip} role="tablist" aria-label="Open files">
      <div className={styles.stripContent}>
        {documents.map((document, index) => (
          <EditorTabChip
            key={document.path}
            document={document}
            selected={document.path === selectedPath}
            canCloseOthers={documents.length > 1}
            canCloseToTheRight={index < documents.length - 1}
            onSelect={select}
            onClose={close}
            onCloseOthers={closeOthers}
            onCloseToTheRight={closeToTheRight}
          />
        ))}
      </div>
    </div>
  )
}

interface EditorTabChipProps {
  document: EditorDocument
  selected: boolean
  /** False when there is nothing to close (the item is then disabled). */
  canCloseOthers: boolean
  canCloseToTheRight: boolean
  onSelect: (document: EditorDocument) => void
  onClose: (document: EditorDocument) => void
  onCloseOthers: (document: EditorDocument) => void
  onCloseToTheRight: (document: EditorDocument) => void
}

/// `EditorTabChip`: file name with a close button, a dot in its place while
/// unsaved (until the pointer is over the tab); the context menu closes it,
/// the others or the tabs to its right.
const EditorTabChip = memo(function EditorTabChip({
  document,
  selected,
  canCloseOthers,
  canCloseToTheRight,
  onSelect,
  onClose,
  onCloseOthers,
  onCloseToTheRight,
}: EditorTabChipProps) {
  const isDirty = useDocumentValue(document, (d) => d.isDirty, false)
  const [hovering, setHovering] = useState(false)
  const [overAccessory, setOverAccessory] = useState(false)

  const items = (): MenuItem[] => [
    { label: 'Close', icon: 'close', onSelect: () => onClose(document) },
    { label: 'Close others', icon: 'close', onSelect: () => onCloseOthers(document), disabled: !canCloseOthers },
    { label: 'Close tabs to the right', icon: 'close', onSelect: () => onCloseToTheRight(document), disabled: !canCloseToTheRight },
  ]

  return (
    <ContextMenu items={items}>
      <Tooltip content={document.path} disabled={overAccessory}>
        <div
          role="tab"
          aria-selected={selected}
          aria-label={`${document.name}${isDirty ? ', unsaved' : ''}`}
          tabIndex={0}
          data-path={document.path}
          className={[styles.chip, selected ? styles.chipSelected : ''].filter(Boolean).join(' ')}
          onClick={() => onSelect(document)}
          onKeyDown={(event) => {
            if (event.key === 'Enter' || event.key === ' ') {
              event.preventDefault()
              onSelect(document)
            }
          }}
          onPointerEnter={() => setHovering(true)}
          onPointerLeave={() => {
            setHovering(false)
            setOverAccessory(false)
          }}
        >
          <span className={styles.chipIcon}>
            <Icon name={fileType(document.path)} size={11.5} />
          </span>
          <span>{document.name}</span>
          <span className={styles.chipAccessory} onPointerEnter={() => setOverAccessory(true)} onPointerLeave={() => setOverAccessory(false)}>
            {isDirty && !hovering ? (
              <span className={styles.dirtyDot} role="img" aria-label="Unsaved changes" />
            ) : (
              <Tooltip content={isDirty ? 'Close (unsaved changes)' : 'Close'}>
                <button
                  type="button"
                  className={styles.chipClose}
                  aria-label={`Close ${document.name}`}
                  onClick={(event) => {
                    event.stopPropagation()
                    onClose(document)
                  }}
                >
                  <Icon name="close" size={10} />
                </button>
              </Tooltip>
            )}
          </span>
        </div>
      </Tooltip>
    </ContextMenu>
  )
})

// MARK: - Breadcrumb

/** Folders › file › class › function around the cursor. */
function Breadcrumb({ document }: { document: EditorDocument }) {
  // The document is mutated in place, so the scope is worked out where its
  // values are read; `scope` holds the last answer until the cursor leaves it.
  const scope = useRef<SymbolInfo | null>(null)
  const symbol = useDocumentValue(document, (d) => (scope.current = enclosingSymbol(scope.current, d)), null)
  const parts = document.path.split('/')
  const names = symbol ? [symbol.parent, symbol.name].filter((name): name is string => !!name) : []
  return (
    <Tooltip content={document.path}>
      <div className={styles.breadcrumb} role="group" aria-label={[document.path, ...names].join(', ')}>
        {parts.map((name, index) => (
          <BreadcrumbPart key={index} text={name} first={index === 0} className={index === parts.length - 1 ? undefined : styles.part} />
        ))}
        {names.map((name, index) => (
          <BreadcrumbPart key={`symbol-${index}`} text={name} className={index === names.length - 1 ? styles.partSymbol : styles.partParent} />
        ))}
      </div>
    </Tooltip>
  )
}

function BreadcrumbPart({ text, first = false, className }: { text: string; first?: boolean; className: string | undefined }) {
  return (
    <>
      {first ? null : (
        <span className={styles.partChevron}>
          <Icon name="chevronRight" size={9} />
        </span>
      )}
      <MiddleTruncate natural text={text} className={className} />
    </>
  )
}

// MARK: - Document

/// `DocumentPane`: the viewer for the document's kind. Only text of a
/// project on a remote host comes over `file/read`; its images and PDFs stay there.
function DocumentPane({ project, document }: { project: ProjectState; document: EditorDocument }) {
  const kind = useDocumentValue(document, (d) => d.kind, 'text')
  return (
    <div className={styles.document}>
      <Breadcrumb document={document} />
      {(kind === 'image' || kind === 'pdf') && project.isRemote ? (
        <EmptyPlaceholder
          icon="remoteProject"
          title="Not available for remote projects"
          subtitle={`Images and PDFs of a project on a remote host are not fetched. Open the file on ${project.hostLabel ?? 'the host'}.`}
        />
      ) : kind === 'image' ? (
        <ImageDocumentView path={documentFilePath(document, project)} />
      ) : kind === 'pdf' ? (
        <PDFDocumentView path={documentFilePath(document, project)} />
      ) : kind === 'binary' ? (
        <BinaryDocumentView project={project} document={document} />
      ) : (
        <TextContent project={project} document={document} />
      )}
    </div>
  )
}

/** `DocumentPane.textContent`: the load error, "Opening…", or banners and the editor. */
function TextContent({ project, document }: { project: ProjectState; document: EditorDocument }) {
  const loadError = useDocumentValue(document, (d) => d.loadError, null)
  const loading = useDocumentValue(document, (d) => d.loading, false)
  // Fetch the language package while `file/read` runs, so the text is
  // coloured from its first frame.
  useEffect(() => preloadLanguage(document.path, document.language), [document])
  if (loadError !== null) {
    return (
      <EmptyPlaceholder icon="warning" title={`Could not open ${document.name}`} subtitle={loadError} actionTitle="Try again" onAction={() => void load(document, project)} />
    )
  }
  if (loading) {
    return (
      <div className={styles.opening}>
        <BrailleSpinner size={14} tint="var(--text-tertiary)" />
        <span className={styles.openingText}>{`Opening ${document.name}…`}</span>
      </div>
    )
  }
  return (
    <>
      <EditorBanners project={project} document={document} />
      <CodeEditor project={project} document={document} />
    </>
  )
}

/** `DocumentPane.banners`: conflict (Reload · Overwrite) and truncated (read-only). */
function EditorBanners({ project, document }: { project: ProjectState; document: EditorDocument }) {
  const conflict = useDocumentValue(document, (d) => d.conflict, false)
  const truncated = useDocumentValue(document, (d) => d.truncated, false)
  const revision = useDocumentValue(document, (d) => d.revision, 0)
  const shownSize = useMemo(
    () => (truncated ? byteCount(new TextEncoder().encode(document.text).length) : ''),
    // `revision` marks the text being replaced; a truncated buffer is read-only otherwise.
    [truncated, document, revision],
  )
  return (
    <>
      {conflict ? (
        <EditorBanner
          icon="warning"
          tint="var(--warning)"
          text={`${document.name} changed on disk since you opened it. Reload it (your edits are lost) or overwrite it.`}
        >
          <AppButton height={28} onClick={() => void load(document, project)}>
            Reload
          </AppButton>
          <AppButton height={28} onClick={() => void save(document, project, true)}>
            Overwrite
          </AppButton>
        </EditorBanner>
      ) : null}
      {truncated ? (
        <EditorBanner icon="info" tint="var(--text-secondary)" text={`Only the first ${shownSize} of the file are shown; it is read-only here.`}>
          <AppButton height={28} onClick={() => useApp.getState().reveal(document.path, project, 'openWithEditor')}>
            Open in default app
          </AppButton>
        </EditorBanner>
      ) : null}
    </>
  )
}

/** `EditorBanner`: icon · two lines of text · actions, on the tint at 8 %, hairline below. */
function EditorBanner({ icon, tint, text, children }: { icon: IconName; tint: string; text: string; children: ReactNode }) {
  return (
    <div className={`${styles.banner} hairline-bottom`} style={{ '--banner-tint': tint } as CSSProperties}>
      <Icon name={icon} size={12} className={styles.bannerIcon} />
      <span className={styles.bannerText}>{text}</span>
      <span className={styles.spacer} />
      <span className={styles.bannerActions}>{children}</span>
    </div>
  )
}
