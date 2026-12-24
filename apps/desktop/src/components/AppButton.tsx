import type { ButtonHTMLAttributes, ReactNode, Ref } from 'react'
import { Icon, type IconName } from '../theme/icons'
import { BrailleSpinner } from './BrailleSpinner'
import styles from './AppButton.module.css'

export interface AppButtonProps extends Omit<ButtonHTMLAttributes<HTMLButtonElement>, 'children'> {
  /** Outlined (the default), filled with the accent colour, or red for what cannot be undone. */
  kind?: 'outline' | 'primary' | 'destructive'
  /** 32 px in windows and cards (the default), 28 in bars, 26 in tight ones. Under 32 the text is 12 px. */
  height?: 32 | 28 | 26
  /** An 11 px icon before the label. */
  icon?: IconName
  /** A spinner in place of the icon; the button is disabled. */
  loading?: boolean
  /** As wide as its container. */
  block?: boolean
  children?: ReactNode
  ref?: Ref<HTMLButtonElement>
}

/** The app's push button (`AppButtonStyle`). */
export function AppButton({ kind = 'outline', height = 32, icon, loading = false, block = false, disabled, className, style, children, ref, ...rest }: AppButtonProps) {
  return (
    <button
      ref={ref}
      type="button"
      {...rest}
      disabled={disabled || loading}
      aria-busy={loading || undefined}
      className={[styles.button, styles[kind], height < 32 ? styles.bar : '', block ? styles.block : '', className ?? ''].filter(Boolean).join(' ')}
      style={{ height, ...style }}
    >
      {loading ? <BrailleSpinner size={11} tint="inherit" /> : icon ? <Icon name={icon} size={11} /> : null}
      {children}
    </button>
  )
}

export interface BareButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  ref?: Ref<HTMLButtonElement>
}

/** A button that looks like its content and fades while pressed (`BareButtonStyle`). */
export function BareButton({ className, ref, ...rest }: BareButtonProps) {
  return <button ref={ref} type="button" {...rest} className={[styles.bare, className ?? ''].filter(Boolean).join(' ')} />
}
