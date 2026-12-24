// Port of apps/macos/ContextAgent's EffortLevel.swift: the reasoning-effort
// levels a model offers (`model.reasoning_effort`).

/** `EffortLevel`. */
export interface EffortLevel {
  /** The config value; "" is Auto (no value sent, the model decides). */
  value: string
  title: string
  description: string
}

export const EFFORT_AUTO: EffortLevel = { value: '', title: 'Auto', description: 'The model decides' }
export const EFFORT_ULTRA: EffortLevel = { value: 'ultra', title: 'Ultra', description: "The model's strongest effort, plus sub-agents in parallel" }
/** `EffortLevel.standard`: offered for a model models.dev does not know. */
export const EFFORT_STANDARD: readonly string[] = ['low', 'medium', 'high']

/** The values models.dev lists, weakest first, with a few words each. */
const KNOWN: readonly EffortLevel[] = [
  { value: 'none', title: 'None', description: 'No reasoning' },
  { value: 'minimal', title: 'Minimal', description: 'Barely any reasoning' },
  { value: 'low', title: 'Low', description: 'Fastest replies' },
  { value: 'medium', title: 'Medium', description: 'Balanced' },
  { value: 'high', title: 'High', description: 'Deeper reasoning' },
  { value: 'xhigh', title: 'Extra high', description: 'Deeper still' },
  { value: 'max', title: 'Max', description: "The model's maximum" },
]

/** `EffortLevel.level(for:)`: the level for a config value; an unknown value gets a plain name of its own. */
export function effortLevel(value: string | null | undefined): EffortLevel {
  const wanted = value ?? ''
  return (
    [EFFORT_AUTO, EFFORT_ULTRA, ...KNOWN].find((level) => level.value === wanted) ?? {
      value: wanted,
      title: wanted.slice(0, 1).toUpperCase() + wanted.slice(1),
      description: "The model's own setting",
    }
  )
}

/// `EffortLevel.levels(for:)`: Auto, the effort values the model accepts as
/// models.dev lists them (`EFFORT_STANDARD` when it does not know the
/// model), then Ultra.
export function effortLevels(values: readonly string[] | null | undefined): EffortLevel[] {
  const own = (values ?? EFFORT_STANDARD).filter((value) => value !== EFFORT_ULTRA.value && value.length > 0)
  return [EFFORT_AUTO, ...own.map(effortLevel), EFFORT_ULTRA]
}

/// `EffortLevel.stops(for:current:)`: the effort slider's stops, weakest
/// first: every level but Auto, which is a switch. A value in use that the
/// model does not offer (set in config.toml, or for another model) keeps a
/// stop of its own.
export function effortStops(values: readonly string[] | null | undefined, current: string): EffortLevel[] {
  const stops = effortLevels(values).filter((level) => level.value !== '')
  if (current !== '' && !stops.some((level) => level.value === current)) stops.push(effortLevel(current))
  return stops.sort((a, b) => rank(a) - rank(b))
}

function rank(level: EffortLevel): number {
  if (level.value === EFFORT_ULTRA.value) return KNOWN.length + 1
  const index = KNOWN.findIndex((known) => known.value === level.value)
  return index < 0 ? KNOWN.length : index
}
