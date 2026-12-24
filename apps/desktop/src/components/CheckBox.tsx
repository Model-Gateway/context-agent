import { Icon } from '../theme/icons'
import styles from './CheckBox.module.css'

export interface CheckBoxProps {
  checked: boolean
  onChange: (checked: boolean) => void
  /** Its name; drawn beside the box with `showsLabel`. */
  label: string
  showsLabel?: boolean
  disabled?: boolean
  className?: string
}

/** A 16 px checkbox, alone or with its label. */
export function CheckBox({ checked, onChange, label, showsLabel = false, disabled, className }: CheckBoxProps) {
  return (
    <button
      type="button"
      role="checkbox"
      aria-checked={checked}
      aria-label={label}
      disabled={disabled}
      className={[styles.checkbox, className ?? ''].filter(Boolean).join(' ')}
      onClick={(event) => {
        event.stopPropagation()
        onChange(!checked)
      }}
    >
      <span className={[styles.box, checked ? styles.on : ''].filter(Boolean).join(' ')}>{checked ? <Icon name="checkmark" size={9} /> : null}</span>
      {showsLabel ? <span className={styles.label}>{label}</span> : null}
    </button>
  )
}
