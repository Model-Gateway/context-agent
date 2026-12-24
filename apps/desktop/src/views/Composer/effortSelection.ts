// Port of `EffortSelection` in apps/macos/ContextAgent/Views/Composer/EffortSlider.swift.

import { useSyncExternalStore } from 'react'
import { errorText } from '../../backend/errors'
import { toasts } from '../../components/toasts'
import { EFFORT_ULTRA, type EffortLevel } from '../../models/effortLevel'
import { useApp } from '../../state/app'

/// The effort being chosen, shared by the composer's chip and the picker's
/// slider. Both show it at once; the configuration gets it when the choice
/// is made (the end of a drag, or a moment after the last arrow key), not
/// at every step on the way.
export class EffortSelection {
  /** What is on the slider while the configuration still says otherwise. */
  private draft: string | null = null
  /** The last level before Auto, which switching Auto off returns to. */
  private remembered: string | null = null
  private chosen: string | null = null
  private waiting: number | null = null
  private saving = false
  private readonly listeners = new Set<() => void>()

  readonly subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener)
    return () => {
      this.listeners.delete(listener)
    }
  }

  readonly snapshot = (): string | null => this.draft

  /** The effort to show; "" is Auto. */
  get value(): string {
    return this.draft ?? configuredEffort()
  }

  /** A step of a drag. */
  preview(value: string): void {
    this.setDraft(value)
  }

  /** `delay` (ms) gathers a row of key presses into one change. */
  choose(value: string, delay = 0): void {
    this.setDraft(value)
    this.chosen = value
    if (this.waiting !== null) window.clearTimeout(this.waiting)
    this.waiting = window.setTimeout(() => {
      this.waiting = null
      void this.save()
    }, delay)
  }

  setAuto(on: boolean, stops: readonly EffortLevel[]): void {
    if (on) {
      if (this.value !== '') this.remembered = this.value
      this.choose('')
    } else {
      this.choose(this.levelWhenLeavingAuto(stops))
    }
  }

  /** Back to the level before Auto, else Medium, else the middle one. */
  private levelWhenLeavingAuto(stops: readonly EffortLevel[]): string {
    for (const value of [this.remembered, 'medium']) {
      if (value !== null && stops.some((stop) => stop.value === value)) return value
    }
    const plain = stops.filter((stop) => stop.value !== EFFORT_ULTRA.value)
    const from = plain.length > 0 ? plain : stops
    return from[Math.floor(Math.max(0, from.length - 1) / 2)]?.value ?? ''
  }

  /** One request at a time; a choice made meanwhile follows it. */
  private async save(): Promise<void> {
    if (this.saving) return
    this.saving = true
    while (this.chosen !== null) {
      const value = this.chosen
      this.chosen = null
      if (value !== configuredEffort()) {
        try {
          await useApp.getState().patchConfig({ 'model.reasoning_effort': value === '' ? null : value })
        } catch (error) {
          if (this.chosen === null) this.setDraft(null)
          const message = errorText(error)
          toasts.push({ message: `Could not change the effort: ${message}`, level: 'error', details: message })
          continue
        }
      }
      if (this.chosen === null && this.draft === value) this.setDraft(null)
    }
    this.saving = false
  }

  private setDraft(value: string | null): void {
    if (this.draft === value) return
    this.draft = value
    for (const listener of [...this.listeners]) listener()
  }
}

function configuredEffort(): string {
  return useApp.getState().config?.model.reasoning_effort ?? ''
}

/** The effort `selection` shows; "" is Auto. */
export function useEffort(selection: EffortSelection): string {
  const draft = useSyncExternalStore(selection.subscribe, selection.snapshot)
  const configured = useApp((state) => state.config?.model.reasoning_effort ?? '')
  return draft ?? configured
}
