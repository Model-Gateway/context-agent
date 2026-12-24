import { memo, useEffect, useRef } from 'react'
import type { FileMatch } from '../../backend/types'
import { BrailleSpinner } from '../../components/BrailleSpinner'
import { MiddleTruncate } from '../../components/MiddleTruncate'
import { SearchField } from '../../components/SearchField'
import { Tooltip } from '../../components/Tooltip'
import { useProjectValue } from '../../state/app'
import { openFirstSearchMatch, openSearchMatch } from '../../state/editor'
import { searchMatchParts, useFileSearch, type FileSearch } from '../../state/fileSearch'
import type { ProjectState } from '../../state/project'
import { fileType, Icon } from '../../theme/icons'
import styles from './SearchPane.module.css'

/** `SearchPane` (Views/Editor/SearchPane.swift): the search field over the matching lines, grouped by file. */
export function SearchPane({ project, search }: { project: ProjectState; search: FileSearch }) {
  useFileSearch(search)
  const fieldRef = useRef<HTMLInputElement>(null)
  const { focusRequest, summary, groups, collapsed, opened } = search

  useEffect(() => {
    fieldRef.current?.focus()
    fieldRef.current?.select()
  }, [focusRequest])

  useEffect(() => {
    if (search.trimmedQuery !== search.answered) search.run(project, 0)
  }, [search, project])

  // Files were saved, or the agent edited them.
  const gitStatus = useProjectValue(project, (p) => p.gitStatus, null)
  const seenStatus = useRef(gitStatus)
  useEffect(() => {
    if (seenStatus.current === gitStatus) return
    seenStatus.current = gitStatus
    search.refresh(project)
  }, [gitStatus, search, project])

  return (
    <div className={styles.root} role="group" aria-label="Search in files">
      <div className={styles.header}>
        <span className={styles.title}>Search</span>
        {search.searching ? <BrailleSpinner size={11} tint="var(--text-tertiary)" /> : null}
      </div>
      <SearchField
        ref={fieldRef}
        className={styles.field}
        placeholder="Find in files…"
        value={search.query}
        onChange={(value) => search.setQuery(value, project)}
        onSubmit={() => openFirstSearchMatch(project)}
      />
      {summary !== null ? (
        <p className={styles.summary} aria-live="polite">
          {summary}
        </p>
      ) : null}
      <div className={styles.results}>
        {groups.map((group) => {
          const isCollapsed = collapsed.has(group.path)
          return (
            <div key={group.path}>
              <SearchFileRow search={search} path={group.path} count={group.matches.length} isCollapsed={isCollapsed} />
              {isCollapsed
                ? null
                : group.matches.map((match) => <SearchMatchRow key={`${match.line}:${match.column}`} project={project} match={match} isSelected={opened !== null && sameMatch(match, opened)} />)}
            </div>
          )
        })}
      </div>
    </div>
  )
}

function sameMatch(a: FileMatch, b: FileMatch): boolean {
  return a.path === b.path && a.line === b.line && a.column === b.column && a.length === b.length && a.text === b.text
}

const SearchFileRow = memo(function SearchFileRow({ search, path, count, isCollapsed }: { search: FileSearch; path: string; count: number; isCollapsed: boolean }) {
  const slash = path.lastIndexOf('/')
  return (
    <Tooltip content={path}>
      <button
        type="button"
        className={styles.file}
        aria-expanded={!isCollapsed}
        aria-label={`${path}, ${count} result${count === 1 ? '' : 's'}`}
        onClick={() => search.toggleCollapsed(path)}
      >
        <span className={styles.chevron}>
          <Icon name={isCollapsed ? 'chevronRight' : 'chevronDown'} size={9} />
        </span>
        <span className={styles.fileIcon}>
          <Icon name={fileType(path)} size={11.5} />
        </span>
        <MiddleTruncate natural text={path.slice(slash + 1)} className={styles.name} />
        <span className={styles.folder}>
          <bdi>{path.slice(0, Math.max(0, slash))}</bdi>
        </span>
        <span className={styles.count}>{count}</span>
      </button>
    </Tooltip>
  )
})

const SearchMatchRow = memo(function SearchMatchRow({ project, match, isSelected }: { project: ProjectState; match: FileMatch; isSelected: boolean }) {
  const { before, found, after } = searchMatchParts(match)
  const help = `Line ${match.line}: ${match.text}`
  return (
    <Tooltip content={help}>
      <button
        type="button"
        className={[styles.match, isSelected ? styles.selected : ''].filter(Boolean).join(' ')}
        aria-label={help}
        aria-current={isSelected || undefined}
        onClick={() => openSearchMatch(match, project)}
      >
        {before}
        <span className={styles.found}>{found}</span>
        {after}
      </button>
    </Tooltip>
  )
})
