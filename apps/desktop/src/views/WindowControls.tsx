import { useEffect, useState } from 'react'
import { getCurrentWindow } from '@tauri-apps/api/window'
import { Tooltip } from '../components/Tooltip'
import { Icon, type IconName } from '../theme/icons'
import styles from './WindowControls.module.css'

/**
 * The caption buttons at the top bar's right end on Windows and Linux,
 * where the window has no native title bar (`decorations: false`):
 * minimize, maximize / restore and close, each a 46 × 52 px hit area over
 * the full bar height; close turns `danger` with a white glyph on hover.
 * macOS keeps its traffic lights (the top bar leaves room for them), so
 * there is no Swift counterpart beyond `TrafficLights` in MainWindow.swift.
 */
export function WindowControls() {
  const [maximized, setMaximized] = useState(false)

  useEffect(() => {
    let disposed = false
    let unlisten: (() => void) | null = null
    const appWindow = getCurrentWindow()
    const refresh = () => {
      appWindow
        .isMaximized()
        .then((value) => {
          if (!disposed) setMaximized(value)
        })
        .catch(() => undefined)
    }
    refresh()
    appWindow
      .onResized(refresh)
      .then((stop) => {
        if (disposed) stop()
        else unlisten = stop
      })
      .catch(() => undefined)
    return () => {
      disposed = true
      unlisten?.()
    }
  }, [])

  const appWindow = () => getCurrentWindow()
  return (
    <div className={styles.controls} role="group" aria-label="Window controls">
      <CaptionButton icon="windowMinimize" label="Minimize" onClick={() => void appWindow().minimize()} />
      <CaptionButton
        icon={maximized ? 'windowRestore' : 'windowMaximize'}
        label={maximized ? 'Restore Down' : 'Maximize'}
        onClick={() => void appWindow().toggleMaximize()}
      />
      <CaptionButton icon="close" label="Close" danger onClick={() => void appWindow().close()} />
    </div>
  )
}

/// The Windows caption glyphs are 10 px with 1 px lines: the size that draws
/// each lucide outline 10 px across.
const GLYPH_SIZES = { windowMinimize: 14.3, windowMaximize: 11, windowRestore: 10, close: 16.7 } satisfies Partial<Record<IconName, number>>

function CaptionButton({ icon, label, danger = false, onClick }: { icon: keyof typeof GLYPH_SIZES; label: string; danger?: boolean; onClick: () => void }) {
  const size = GLYPH_SIZES[icon]
  return (
    <Tooltip content={label} delay={700}>
      <button type="button" className={[styles.button, danger ? styles.close : ''].filter(Boolean).join(' ')} aria-label={label} onClick={onClick}>
        {/* Line widths are in lucide's units, 20 of them across the glyph's box. */}
        <Icon name={icon} size={size} style={{ strokeWidth: 20 / size }} />
      </button>
    </Tooltip>
  )
}
