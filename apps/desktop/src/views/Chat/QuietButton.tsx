// `QuietButton` of apps/macos/ContextAgent/Views/Chat/ChangesCardView.swift.

import { BareButton, type BareButtonProps } from '../../components/AppButton'
import styles from './QuietButton.module.css'

/** A 28 px button without a border. */
export function QuietButton({ className, ...rest }: BareButtonProps) {
  return <BareButton {...rest} className={[styles.quiet, className ?? ''].filter(Boolean).join(' ')} />
}
