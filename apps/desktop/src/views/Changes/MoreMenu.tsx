import { MenuButton, type MenuItems } from '../../components/Menu'
import { Icon } from '../../theme/icons'
import styles from './MoreMenu.module.css'

/** "…" with a menu. */
export function MoreMenu({ label, items }: { label: string; items: () => MenuItems }) {
  return (
    <MenuButton items={items} align="end" help={label} aria-label={label} className={styles.more}>
      <Icon name="more" size={12} />
    </MenuButton>
  )
}
