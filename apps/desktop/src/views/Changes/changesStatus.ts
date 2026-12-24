// `ChangesStatus` (ChangesView.swift): what a git status letter means, shared
// with the Files tab.

export function changesStatusLabel(code: string): string {
  switch (code) {
    case 'M':
      return 'Edited'
    case 'A':
    case '?':
      return 'New'
    case 'D':
      return 'Deleted'
    case 'R':
      return 'Renamed'
    case 'C':
      return 'Copied'
    case 'T':
      return 'Type changed'
    case 'U':
      return 'Conflict'
    case '!':
      return 'Ignored'
    default:
      return 'Changed'
  }
}

/** The status's colour as a CSS value. */
export function changesStatusTint(code: string): string {
  switch (code) {
    case 'M':
    case 'T':
      return 'var(--warning)'
    case 'A':
    case '?':
      return 'var(--success)'
    case 'D':
    case 'U':
      return 'var(--danger)'
    case 'R':
    case 'C':
      return 'var(--accent)'
    default:
      return 'var(--text-tertiary)'
  }
}

export const ChangesStatus = { label: changesStatusLabel, tint: changesStatusTint }

/** `(path as NSString).lastPathComponent`; a new folder is listed as "folder/". */
export function lastPathComponent(path: string): string {
  const trimmed = path.endsWith('/') ? path.slice(0, -1) : path
  return trimmed.slice(trimmed.lastIndexOf('/') + 1)
}

/** `(path as NSString).deletingLastPathComponent`, "" for a top-level file. */
export function directoryOf(path: string): string {
  const trimmed = path.endsWith('/') ? path.slice(0, -1) : path
  const slash = trimmed.lastIndexOf('/')
  return slash < 0 ? '' : trimmed.slice(0, slash)
}

/** "1 file", "3 files". */
export function counted(count: number, noun: string): string {
  return `${count} ${noun}${count === 1 ? '' : 's'}`
}
