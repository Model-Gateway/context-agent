import type { McpToolInfo, McpToolPermission } from '../../backend/types'
import { MenuButton } from '../../components/Menu'
import { Icon, type IconName } from '../../theme/icons'
import styles from './ToolPermissionButton.module.css'

/** `ToolPermissionLook`: icon, tint and wording for one permission state. */
interface ToolPermissionLook {
  title: string
  detail: string
  icon: IconName
  tint: string
}

const ALLOW: ToolPermissionLook = { title: 'Always allow', detail: 'Runs without asking', icon: 'checkFill', tint: 'var(--success)' }
const ASK: ToolPermissionLook = { title: 'Always ask', detail: 'Asks every time, under every profile but Bypass', icon: 'approval', tint: 'var(--accent)' }

/** `ToolPermissionLook.annotated(_:)`: what the server's annotations and the chat's profile decide. */
function annotated(tool: McpToolInfo): ToolPermissionLook {
  if (tool.read_only) return { title: 'Default', detail: 'Read-only: runs without asking', icon: 'check', tint: 'var(--success)' }
  if (tool.destructive) return { title: 'Default', detail: 'Destructive: asks under Ask and Auto', icon: 'warningFill', tint: 'var(--danger)' }
  return { title: 'Default', detail: 'Asks under the Ask profile', icon: 'approval', tint: 'var(--text-tertiary)' }
}

/** `ToolPermissionLook.current(tool:override:bypass:)`. */
function currentLook(tool: McpToolInfo, override: McpToolPermission | null, bypass: boolean): ToolPermissionLook {
  switch (override) {
    case 'allow':
      return ALLOW
    case 'ask':
      return ASK
    default:
      if (bypass) return { title: 'Bypassed', detail: 'Runs without asking (the app bypasses permissions)', icon: 'boltFill', tint: 'var(--warning)' }
      return annotated(tool)
  }
}

export interface ToolPermissionButtonProps {
  tool: McpToolInfo
  /** The tool's own setting (`[mcp.servers.<name>.permissions]`); null is Default. */
  override: McpToolPermission | null
  /** The app's "Bypass permissions" switch. */
  bypass: boolean
  enabled: boolean
  onSelect: (permission: McpToolPermission | null) => void
}

/**
 * `ToolPermissionButton` (Views/Apps/AppsView.swift): a tool's permission
 * icon on the app page — what happens when the agent calls it (its own
 * setting, else the app's bypass, else the server's annotations) with a
 * small chevron. Clicking opens a menu: Default (described for this tool),
 * Always allow, Always ask.
 */
export function ToolPermissionButton({ tool, override, bypass, enabled, onSelect }: ToolPermissionButtonProps) {
  const look = currentLook(tool, override, bypass)
  const fallback: ToolPermissionLook = bypass
    ? { title: 'Default', detail: 'Runs without asking while the app bypasses permissions', icon: 'boltFill', tint: 'var(--warning)' }
    : annotated(tool)
  const options: { value: McpToolPermission | null; look: ToolPermissionLook }[] = [
    { value: null, look: fallback },
    { value: 'allow', look: ALLOW },
    { value: 'ask', look: ASK },
  ]
  return (
    <MenuButton
      className={`hover-highlight ${styles.button}`}
      disabled={!enabled}
      help={`${look.title}: ${look.detail} · click to change`}
      aria-label={`Permission for ${tool.name}: ${look.title}`}
      items={[
        { type: 'header', label: tool.name },
        ...options.map((option) => ({
          label: option.look.title,
          icon: option.look.icon,
          tint: option.look.tint,
          note: option.look.detail,
          checked: option.value === override,
          onSelect: () => {
            if (option.value !== override) onSelect(option.value)
          },
        })),
      ]}
    >
      <Icon name={look.icon} size={12} style={{ color: look.tint }} />
      <Icon name="chevronDown" size={7} className={styles.chevron} />
    </MenuButton>
  )
}
