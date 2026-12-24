// Port of `SidebarOrder` (apps/macos/ContextAgent/Views/Sidebar/SidebarReorder.swift)
// and the order part of SidebarProjects.swift: the order the sidebar's
// projects and chats were dragged into.

import { getPref, setPref } from './preferences'

/// `SidebarOrder.arrange`: `rows` in the order of `order` (their keys). A row
/// it does not name follows the row it follows in `rows`, or, with
/// `newFirst`, comes before every named one (a chat started since).
export function arrange<Row>(rows: readonly Row[], order: readonly string[], key: (row: Row) => string, newFirst = false): Row[] {
  if (order.length === 0) return [...rows]
  const ranks = new Map<string, number>()
  order.forEach((name, index) => {
    if (!ranks.has(name)) ranks.set(name, index)
  })
  const rank = (row: Row) => ranks.get(key(row))
  const named = rows.filter((row) => rank(row) !== undefined).sort((a, b) => (rank(a) ?? 0) - (rank(b) ?? 0))
  if (newFirst) return [...rows.filter((row) => rank(row) === undefined), ...named]
  const result = named
  rows.forEach((row, index) => {
    if (rank(row) !== undefined) return
    const previous = index > 0 ? rows[index - 1] : undefined
    result.splice(previous === undefined ? 0 : result.indexOf(previous) + 1, 0, row)
  })
  return result
}

/** `SidebarOrder.moved`: `keys` with `key` taken out and put back at `to`. */
export function moved(keys: readonly string[], key: string, to: number): string[] {
  const rest = keys.filter((candidate) => candidate !== key)
  rest.splice(Math.min(Math.max(to, 0), rest.length), 0, key)
  return rest
}

/// `SidebarOrder.merge`: the new order of the keys on show, with the
/// remembered ones that are not (closed projects) kept near their old
/// neighbours.
function merge(keys: readonly string[], old: readonly string[]): string[] {
  return arrange([...old, ...keys.filter((key) => !old.includes(key))], keys, (key) => key)
}

/** The key of a host's list in `projectOrder` (null: this computer). */
export function projectOrderKey(hostId: string | null): string {
  return hostId ?? 'local'
}

/** `moveSidebarProject`: the row `key` was dropped at `index` of the host's rows, whose keys are `keys`. */
export function moveSidebarProject(keys: readonly string[], key: string, index: number, hostId: string | null): void {
  const all = getPref('projectOrder')
  const name = projectOrderKey(hostId)
  setPref('projectOrder', { ...all, [name]: merge(moved(keys, key, index), all[name] ?? []) })
}

/** `moveSidebarChat`: the chat `id` was dropped at `index` of the project's chats, whose ids are `ids`. */
export function moveSidebarChat(ids: readonly string[], id: string, index: number, projectKey: string): void {
  setPref('chatOrder', { ...getPref('chatOrder'), [projectKey]: moved(ids, id, index) })
}

/** "Sort chats by most recent": forgets the order the project's chats were dragged into. */
export function clearChatOrder(projectKey: string): void {
  const next = { ...getPref('chatOrder') }
  delete next[projectKey]
  setPref('chatOrder', next)
}

/** Chats shown before "Show more" (`SidebarFold.chatLimit`). */
export const CHAT_LIMIT = 12

/// `Preferences.surfaceChat`: a chat was used: one ordered below the
/// sidebar's fold loses its place, so it is back on top instead of out of sight.
export function surfaceChat(sessionId: string, projectKey: string): void {
  const all = getPref('chatOrder')
  const order = all[projectKey]
  if (!order || order.indexOf(sessionId) < CHAT_LIMIT) return
  setPref('chatOrder', { ...all, [projectKey]: order.filter((id) => id !== sessionId) })
}
