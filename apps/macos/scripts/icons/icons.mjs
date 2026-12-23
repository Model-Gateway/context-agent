#!/usr/bin/env node
// Draws the app's icons: Lucide's shapes (https://lucide.dev, ISC), read from
// the desktop app's node_modules, written as custom symbols into
// ContextAgent/Resources/Assets.xcassets/Icons. Run it after changing the
// lists below:
//
//   node apps/macos/scripts/icons/icons.mjs
//
// A symbol's name in the app is its Lucide name ("git-branch"); the ones
// drawn here are under `drawn`.
import { spawnSync } from 'node:child_process'
import { mkdirSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const lucide = join(here, '../../../desktop/node_modules/lucide-react/dist/esm/icons')
const output = join(here, '../../ContextAgent/Resources/Assets.xcassets/Icons')

const names = `
a-large-small activity arrow-down arrow-down-to-line arrow-up arrow-up-right asterisk
badge-check badge-x bot box brain brain-circuit bug check chevron-down chevron-left
chevron-right chevron-up chevrons-down-up circle circle-check circle-dollar-sign circle-plus
circle-slash circle-stop circle-user circle-x clock code-xml compass contrast copy credit-card
database download drama ellipsis external-link eye file file-archive file-braces file-code
file-cog file-down  file-plus file-spreadsheet file-terminal file-text files flag
flame folder folder-open folder-plus gift git-branch git-branch-plus git-commit-horizontal
git-compare git-fork git-merge plug unplug copy-plus globe grid-3x3 hammer hand hard-drive hexagon rotate-ccw-clock house image info key
laptop layout-grid library-big list list-checks list-filter list-ordered list-tree lock lock-open log-out
message-circle message-circle-question-mark message-square-text minimize-2 minus octagon-x
package paintbrush panel-left panel-right paperclip pencil pin play plus puzzle refresh-cw rotate-cw
scan-search scissors search server settings shield-alert shield-check sparkle square
square-function square-mouse-pointer square-pen stethoscope terminal text-cursor-input trash
triangle-alert type undo-2 user-key users variable wand-sparkles whole-word wrench x zap
chart-no-axes-column message-square
`.trim().split(/\s+/)

// `fill`: shapes filled as well as stroked. `cut`: strokes cut out of them.
const gauge = (needle) => ({
  stroke: ['M3.34 19a10 10 0 1 1 17.32 0', needle],
  fill: ['M11.2 14a.8.8 0 1 0 1.6 0a.8.8 0 1 0-1.6 0'],
})
const disc = 'M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0'
const drawn = {
  stop: { fill: ['M8 5.9h8a2.1 2.1 0 0 1 2.1 2.1v8a2.1 2.1 0 0 1-2.1 2.1H8A2.1 2.1 0 0 1 5.9 16V8A2.1 2.1 0 0 1 8 5.9z'] },
  'radio-on': { stroke: [disc], fill: ['M8.6 12a3.4 3.4 0 1 0 6.8 0a3.4 3.4 0 1 0-6.8 0'] },
  'circle-check-fill': { fill: [disc], cut: ['m9 12 2 2 4-4'] },
  'circle-x-fill': { fill: [disc], cut: ['m15 9-6 6', 'm9 9 6 6'] },
  'circle-zap-fill': { fill: [disc], cut: ['M13.2 6.2 8.4 13h3.4l-1 4.8 4.8-6.8h-3.4z'] },
  'square-check-fill': { fill: ['M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z'], cut: ['m9 12 2 2 4-4'] },
  'triangle-alert-fill': { fill: ['m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3'], cut: ['M12 9v4', 'M12 17h.01'] },
  'gauge-0': gauge('M12 14 7.24 16.75'),
  'gauge-33': gauge('M12 14 8.46 9.79'),
  'gauge-50': gauge('M12 14 12 8.5'),
  'gauge-67': gauge('M12 14 15.54 9.79'),
  'gauge-100': gauge('M12 14 16.76 16.75'),
}
// Under another name: Xcode's generated constants drop a trailing "-image".
const renamed = { 'file-picture': 'file-image' }
const filled = { 'flag-fill': 'flag', 'pin-fill': 'pin' }

const number = (value, fallback = 0) => (value === undefined ? fallback : Number(value))

/** Any Lucide element as path data. */
function pathData([tag, a]) {
  switch (tag) {
    case 'path': return a.d
    case 'line': return `M${a.x1} ${a.y1}L${a.x2} ${a.y2}`
    case 'polyline': return `M${a.points}`
    case 'polygon': return `M${a.points}z`
    case 'circle':
    case 'ellipse': {
      const cx = number(a.cx), cy = number(a.cy), rx = number(a.rx, a.r), ry = number(a.ry, a.r)
      return `M${cx - rx} ${cy}a${rx} ${ry} 0 1 0 ${2 * rx} 0a${rx} ${ry} 0 1 0 ${-2 * rx} 0z`
    }
    case 'rect': {
      const x = number(a.x), y = number(a.y), w = number(a.width), h = number(a.height), r = Math.min(number(a.rx, a.ry ?? 0), w / 2, h / 2)
      if (!r) return `M${x} ${y}h${w}v${h}h${-w}z`
      const arc = (dx, dy) => `a${r} ${r} 0 0 1 ${dx} ${dy}`
      return `M${x + r} ${y}h${w - 2 * r}${arc(r, r)}v${h - 2 * r}${arc(-r, r)}h${2 * r - w}${arc(-r, -r)}v${2 * r - h}${arc(r, -r)}z`
    }
    default: throw new Error(`cannot draw <${tag}>`)
  }
}

async function shapes(name) {
  const { __iconData } = await import(pathToFileURL(join(lucide, `${name}.mjs`)).href)
  return __iconData.node.map(pathData)
}

const icons = { ...drawn }
for (const name of names) icons[name] = { stroke: await shapes(name) }
for (const [name, source] of Object.entries(renamed)) icons[name] = { stroke: await shapes(source) }
for (const [name, source] of Object.entries(filled)) icons[name] = { stroke: await shapes(source), fill: await shapes(source) }

const swift = spawnSync('xcrun', ['swift', join(here, 'outline.swift')], { input: JSON.stringify(icons), maxBuffer: 1 << 28 })
if (swift.status !== 0) throw new Error(String(swift.stderr))
const outlines = JSON.parse(String(swift.stdout))

// Apple's symbol template: 100 units to the point size, the baseline of the
// medium scale at y = 1126, cap height 70.459. Lucide's 24-unit box is centred
// on the capitals at 1.2 times the point size, so that an icon at a given
// font size is as large as the SF Symbol it replaced.
const left = 1390, scale = 1.2 * 100 / 24, inset = 1.5
const right = left + (24 - 2 * inset) * scale
const template = (d) => `<?xml version="1.0" encoding="UTF-8"?>
<svg version="1.1" xmlns="http://www.w3.org/2000/svg" width="3300" height="2200">
 <g id="Notes"><text id="template-version" transform="matrix(1 0 0 1 3036 1933)">Template v.3.0</text></g>
 <g id="Guides">
  <line id="Baseline-S" x1="263" x2="3036" y1="696" y2="696"/><line id="Capline-S" x1="263" x2="3036" y1="625.541" y2="625.541"/>
  <line id="Baseline-M" x1="263" x2="3036" y1="1126" y2="1126"/><line id="Capline-M" x1="263" x2="3036" y1="1055.54" y2="1055.54"/>
  <line id="Baseline-L" x1="263" x2="3036" y1="1556" y2="1556"/><line id="Capline-L" x1="263" x2="3036" y1="1485.54" y2="1485.54"/>
  <line id="left-margin-Regular-M" x1="${left}" x2="${left}" y1="1030.785" y2="1150.121"/><line id="right-margin-Regular-M" x1="${right}" x2="${right}" y1="1030.785" y2="1150.121"/>
 </g>
 <g id="Symbols"><g id="Regular-M" transform="matrix(${scale} 0 0 ${scale} ${left - inset * scale} ${1126 - 35.23 - 12 * scale})"><path d="${d}"/></g></g>
</svg>
`
const info = { info: { author: 'xcode', version: 1 } }
const write = (path, value) => writeFileSync(path, typeof value === 'string' ? value : JSON.stringify(value, null, 2) + '\n')
mkdirSync(output, { recursive: true })
write(join(output, 'Contents.json'), info)
for (const [name, d] of Object.entries(outlines)) {
  const folder = join(output, `${name}.symbolset`)
  mkdirSync(folder, { recursive: true })
  write(join(folder, 'Contents.json'), { ...info, symbols: [{ filename: `${name}.svg`, idiom: 'universal' }] })
  write(join(folder, `${name}.svg`), template(d))
}
console.log(`${Object.keys(outlines).length} icons`)
