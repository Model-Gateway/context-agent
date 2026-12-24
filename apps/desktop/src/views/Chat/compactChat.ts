import { createContext, useContext } from 'react'

/// The chat is in the editor's narrow side pane rather than the centre of
/// the window: tighter margins, and only what fits 350 px
/// (`isCompactChat` in Theme/Modifiers.swift).
export const CompactChatContext = createContext(false)

export const useIsCompactChat = (): boolean => useContext(CompactChatContext)
