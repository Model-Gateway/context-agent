import { useId, type ComponentType, type CSSProperties, type SVGProps } from 'react'
import {
  ALargeSmall,
  Activity,
  ArrowDown,
  ArrowDownToLine,
  ArrowUp,
  ArrowUpRight,
  Asterisk,
  BadgeCheck,
  BadgeX,
  Bot,
  Box,
  Brain,
  BrainCircuit,
  Bug,
  ChartNoAxesColumn,
  Check,
  ChevronDown,
  ChevronLeft,
  ChevronRight,
  ChevronUp,
  ChevronsDownUp,
  Circle,
  CircleCheck,
  CircleDollarSign,
  CirclePlus,
  CircleSlash,
  CircleStop,
  CircleUser,
  CircleX,
  Clipboard,
  Clock,
  CodeXml,
  Compass,
  Contrast,
  Copy,
  CopyPlus,
  CreditCard,
  Database,
  Download,
  Drama,
  Ellipsis,
  ExternalLink,
  Eye,
  File,
  FileArchive,
  FileBraces,
  FileCode,
  FileCog,
  FileDown,
  FileImage,
  FilePlus,
  FileSpreadsheet,
  FileTerminal,
  FileText,
  Files,
  Flag,
  Flame,
  Folder,
  FolderOpen,
  FolderPlus,
  Gift,
  GitBranch,
  GitBranchPlus,
  GitCommitHorizontal,
  GitCompare,
  GitFork,
  GitMerge,
  Globe,
  Grid3x3,
  Hammer,
  Hand,
  HardDrive,
  Hexagon,
  House,
  Image as ImageIcon,
  Info,
  Key,
  Laptop,
  LayoutGrid,
  LibraryBig,
  List,
  ListChecks,
  ListFilter,
  ListOrdered,
  ListTree,
  Lock,
  LockOpen,
  LogOut,
  MessageCircle,
  MessageCircleQuestionMark,
  MessageSquareText,
  Minimize2,
  Minus,
  OctagonX,
  Package,
  Paintbrush,
  PanelLeft,
  PanelRight,
  Paperclip,
  Pencil,
  Pin,
  Play,
  Plug,
  Plus,
  Puzzle,
  RefreshCw,
  RotateCcwClock,
  RotateCw,
  ScanSearch,
  Scissors,
  Search,
  Server,
  Settings,
  ShieldAlert,
  ShieldCheck,
  Sparkle,
  Square,
  SquareFunction,
  SquareMousePointer,
  SquarePen,
  Stethoscope,
  Terminal,
  TextCursorInput,
  Trash,
  TriangleAlert,
  Type,
  Undo2,
  Unplug,
  UserKey,
  Users,
  Variable,
  WandSparkles,
  WholeWord,
  Wrench,
  X,
  Zap,
  createLucideIcon,
  type LucideIcon,
} from 'lucide-react'

interface GlyphProps extends Omit<SVGProps<SVGSVGElement>, 'ref'> {
  size?: number
}

type Glyph = ComponentType<GlyphProps>

// Icons Lucide does not have, drawn on its 24-unit grid by
// apps/macos/scripts/icons/icons.mjs.

const Stop = createLucideIcon('stop', [['rect', { x: '5.9', y: '5.9', width: '12.2', height: '12.2', rx: '2.1', fill: 'currentColor', key: 'stop' }]])

const RadioOn = createLucideIcon('radio-on', [
  ['circle', { cx: '12', cy: '12', r: '10', key: 'ring' }],
  ['circle', { cx: '12', cy: '12', r: '3.4', fill: 'currentColor', key: 'dot' }],
])

/** Lucide's gauge arc with the needle at a level. */
function gauge(name: string, needle: string): LucideIcon {
  return createLucideIcon(name, [
    ['path', { d: 'M3.34 19a10 10 0 1 1 17.32 0', key: 'arc' }],
    ['path', { d: needle, key: 'needle' }],
    ['circle', { cx: '12', cy: '14', r: '0.8', fill: 'currentColor', key: 'hub' }],
  ])
}
const Gauge0 = gauge('gauge-0', 'M12 14 7.24 16.75')
const Gauge33 = gauge('gauge-33', 'M12 14 8.46 9.79')
const Gauge50 = gauge('gauge-50', 'M12 14 12 8.5')
const Gauge67 = gauge('gauge-67', 'M12 14 15.54 9.79')
const Gauge100 = gauge('gauge-100', 'M12 14 16.76 16.75')

/** A filled shape with strokes cut out of it, so that what lies behind shows through. */
function cutOut(shape: string, cut: string): Glyph {
  return function CutOut({ size = 24, children, ...props }) {
    const mask = useId()
    return (
      <svg
        xmlns="http://www.w3.org/2000/svg"
        width={size}
        height={size}
        fill="currentColor"
        stroke="currentColor"
        strokeLinecap="round"
        strokeLinejoin="round"
        {...props}
      >
        {children}
        <mask id={mask} maskUnits="userSpaceOnUse" x="0" y="0" width="24" height="24">
          <rect width="24" height="24" fill="#fff" stroke="none" />
          <path d={cut} fill="none" stroke="#000" />
        </mask>
        <path d={shape} mask={`url(#${mask})`} />
      </svg>
    )
  }
}
const DISC = 'M2 12a10 10 0 1 0 20 0a10 10 0 1 0-20 0'
const CircleCheckFill = cutOut(DISC, 'm9 12 2 2 4-4')
const CircleXFill = cutOut(DISC, 'm15 9-6 6m0-6 6 6')
const CircleZapFill = cutOut(DISC, 'M13.2 6.2 8.4 13h3.4l-1 4.8 4.8-6.8h-3.4z')
const SquareCheckFill = cutOut('M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z', 'm9 12 2 2 4-4')
const TriangleAlertFill = cutOut('m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3', 'M12 9v4M12 17h.01')

/**
 * Every icon used in the app, in one place: Lucide's, as in the macOS app's
 * `Icons.swift` and `scripts/icons/icons.mjs`. The first groups carry the
 * Swift names; the rest are glyphs the Swift views write inline by their
 * Lucide name, under a name for what they stand for.
 */
export const Icons = {
  welcome: Hand,
  newChat: Plus,
  projects: FolderPlus,
  changes: GitBranch,
  project: Box,
  inspector: PanelRight,
  settings: Settings,
  search: Search,
  filter: ListFilter,
  send: ArrowUp,
  stop: Stop,
  queued: Clock,
  attach: Plus,
  model: Asterisk,
  copy: Copy,
  check: CircleCheck,
  failed: CircleX,
  stopped: CircleStop,
  approval: Hand,
  permissionAuto: Zap,
  permissionBypass: ShieldAlert,
  effort: Gauge50,
  agents: Bot,
  agentExplore: Search,
  agentImplement: Hammer,
  validationPass: BadgeCheck,
  validationFail: BadgeX,
  chevronDown: ChevronDown,
  chevronRight: ChevronRight,
  chevronLeft: ChevronLeft,
  chevronUp: ChevronUp,
  folder: Folder,
  branch: GitBranch,
  pin: Pin,
  pinned: Pin, // filled, see SOLID
  close: X,
  refresh: RotateCw,
  warning: TriangleAlert,
  info: Info,
  thinking: Brain,
  file: FileText,
  editor: CodeXml,
  save: Download,
  terminal: Terminal,
  browser: Globe,
  mcp: Puzzle,
  apps: LayoutGrid,
  run: Play,
  memory: BrainCircuit,
  context: ScanSearch,
  prompt: FileText,
  copied: Check,
  clear: CircleXFill,
  openFull: ExternalLink,
  chat: MessageCircle,
  key: Key,
  doctor: Stethoscope,
  chart: ChartNoAxesColumn,
  trash: Trash,
  follow: ArrowDownToLine,
  arrowDown: ArrowDown,
  addCustom: CirclePlus,
  fix: Wrench,
  refactor: RefreshCw,
  pricing: CircleDollarSign,
  byok: Key,
  spending: Gauge33,
  billing: CreditCard,
  appearance: Contrast,
  radioOn: RadioOn,
  radioOff: Circle,
  externalLink: ArrowUpRight,
  edit: Pencil,
  undo: Undo2,
  reveal: FolderOpen,
  merge: GitMerge,
  newFile: FilePlus,
  more: Ellipsis,
  // Changes
  stage: Plus,
  unstage: Minus,
  discard: Undo2,
  commit: CircleCheck,
  commitDot: GitCommitHorizontal,
  push: ArrowUp,
  pull: ArrowDown,
  fetch: RefreshCw,
  generate: Sparkle,
  commits: RotateCcwClock,
  newBranch: GitBranchPlus,
  // Account (ModelGateway)
  account: CircleUser,
  signIn: UserKey,
  signOut: LogOut,
  gateway: Globe,
  usage: Grid3x3,
  plan: CreditCard,
  contextCredit: Gift,
  invite: Users,
  worktree: GitFork,
  remoteHost: Server,
  remoteProject: HardDrive,

  // starter(kind) and fileType(path)
  bug: Bug,
  eye: Eye,
  scissors: Scissors,
  textBubble: MessageSquareText,
  json: FileBraces,
  fileConfig: FileCog,
  fileScript: FileTerminal,
  fileImage: FileImage,
  fileTable: FileSpreadsheet,
  fileCode: FileCode,
  database: Database,

  // Tools and the transcript
  activity: Activity,
  compare: GitCompare,
  code: SquareFunction,
  writeFile: SquarePen,
  fetchPage: Compass,
  question: MessageCircleQuestionMark,
  checkmark: Check,
  checkFill: CircleCheckFill,
  failedFill: CircleXFill,
  warningFill: TriangleAlertFill,
  checkboxOn: SquareCheckFill,
  checkboxOff: Square,
  report: Flag,
  reported: Flag, // filled, see SOLID
  compact: Minimize2,
  error: OctagonX,

  // Files, media and folders
  files: Files,
  plainFile: File,
  folderOpen: FolderOpen,
  folderFill: Folder, // filled, see SOLID
  newFolder: FolderPlus,
  collapseAll: ChevronsDownUp,
  duplicate: CopyPlus,
  clipboard: Clipboard,
  home: House,
  showHidden: Eye,
  image: ImageIcon,
  archive: FileArchive,
  paperclip: Paperclip,

  // Remote hosts
  connect: Plug,
  disconnect: Unplug,

  // Models
  toolUse: Wrench,
  vision: Eye,
  openWeights: LockOpen,
  effortAuto: WandSparkles,
  effortNone: CircleSlash,
  effortMinimal: Gauge0,
  effortLow: Gauge33,
  effortMedium: Gauge50,
  effortHigh: Gauge67,
  effortExtraHigh: Gauge100,
  effortMax: Flame,

  // Apps
  lock: Lock,
  boltShield: ShieldCheck,
  boltFill: CircleZapFill,
  computerUse: SquareMousePointer,
  books: LibraryBig,
  docDown: FileDown,
  theaterMasks: Drama,
  listNumber: ListOrdered,
  checklist: ListChecks,
  tree: ListTree,
  paintbrush: Paintbrush,
  laptop: Laptop,
  shippingBox: Package,
  logo: Asterisk,
  tools: Wrench,

  // The completion popup's kinds; structs and classes use `shippingBox`, modules `folder`.
  symbolFunction: SquareFunction,
  symbolEnum: List,
  symbolTypeAlias: Type,
  symbolVariable: Variable,
  symbolKeyword: ALargeSmall,
  symbolSnippet: TextCursorInput,
  symbolWord: WholeWord,
  symbolOther: Hexagon,

  // The Windows / Linux caption buttons (macOS has traffic lights).
  windowMinimize: Minus,
  windowMaximize: Square,
  windowRestore: Copy,
  sidebarLeft: PanelLeft,
} as const satisfies Record<string, Glyph>

/** A key of the `Icons` catalogue. */
export type IconName = keyof typeof Icons

/** Outlines drawn filled. */
const SOLID: ReadonlySet<IconName> = new Set<IconName>(['pinned', 'reported', 'folderFill'])

/** `Icons.starter(kind)`: the glyph of a `suggest/starters` kind. */
export function starter(kind: string): IconName {
  switch (kind) {
    case 'fix':
      return 'bug'
    case 'explain':
      return 'context'
    case 'refactor':
      return 'refactor'
    case 'test':
      return 'check'
    case 'docs':
      return 'file'
    case 'review':
      return 'eye'
    case 'feature':
      return 'generate'
    case 'cleanup':
      return 'scissors'
    default:
      return 'textBubble'
  }
}

const FILE_TYPES: ReadonlyMap<string, IconName> = new Map(
  (
    [
      ['json', 'json jsonc'],
      ['fileConfig', 'toml yaml yml ini cfg conf plist env lock'],
      ['fileScript', 'sh bash zsh fish ps1'],
      ['fileImage', 'png jpg jpeg gif webp heic avif ico bmp tiff'],
      ['fileTable', 'csv tsv xlsx'],
      ['database', 'sql db sqlite'],
      [
        'fileCode',
        'html htm xhtml xml svg vue svelte jsx tsx astro css scss sass less swift rs py js mjs cjs ts go c h cc cpp hpp m mm java kt kts rb php cs scala lua dart zig ex exs hs',
      ],
    ] satisfies [IconName, string][]
  ).flatMap(([icon, extensions]) => extensions.split(' ').map((extension): [string, IconName] => [extension, icon])),
)

/** `Icons.fileType(path)`: the file-type glyph for a path, by extension. */
export function fileType(path: string): IconName {
  const name = path.split(/[\\/]/).pop() ?? ''
  const dot = name.lastIndexOf('.')
  return (dot > 0 ? FILE_TYPES.get(name.slice(dot + 1).toLowerCase()) : undefined) ?? 'file'
}

/** `Icons.app(symbol)`: the glyph of an app in the catalog, which names SF Symbols. */
export function appSymbol(symbol: string): IconName {
  switch (symbol) {
    case 'macwindow.and.cursorarrow':
      return 'computerUse'
    case 'books.vertical':
      return 'books'
    case 'arrow.down.doc':
      return 'docDown'
    case 'theatermasks':
      return 'theaterMasks'
    case 'list.number':
      return 'listNumber'
    case 'brain':
      return 'thinking'
    case 'checklist':
      return 'checklist'
    case 'chevron.left.forwardslash.chevron.right':
      return 'editor'
    case 'cylinder.split.1x2':
      return 'database'
    case 'exclamationmark.triangle':
      return 'warning'
    case 'magnifyingglass':
      return 'search'
    case 'paintbrush.pointed':
      return 'paintbrush'
    case 'wrench.and.screwdriver':
      return 'fix'
    default:
      return 'mcp'
  }
}

/**
 * Lucide draws in a 24-unit box with 2 units of padding on every side.
 * Drawing only the 20 units inside makes `size` mean the Swift point size
 * (icons.mjs scales the same way): the glyph is 1.2 times plain Lucide in
 * the same layout box. The strokes may reach past the box, so the SVG does
 * not clip.
 */
const VIEW_BOX = '2 2 20 20'
/** `lineWidth` in apps/macos/scripts/icons/outline.swift. */
const STROKE_WIDTH = 1.75

export interface IconProps {
  name: IconName
  /** The Swift point size (`.font(.system(size:))`); 16 by default. */
  size?: number
  /** @deprecated Every icon has the same weight; this does nothing. */
  strokeWidth?: number
  className?: string
  style?: CSSProperties
  /** Decorative by default; pass a label to expose the icon on its own. */
  'aria-label'?: string
  'aria-hidden'?: boolean
  title?: string
}

/** `Image(icon:)` of the macOS app, in the current text colour. Decorative unless given an `aria-label`. */
export function Icon({ name, size = 16, className, style, title, ...aria }: IconProps) {
  const Component: Glyph = Icons[name]
  const label = aria['aria-label']
  const hidden = aria['aria-hidden'] ?? !label
  return (
    <Component
      size={size}
      strokeWidth={STROKE_WIDTH}
      viewBox={VIEW_BOX}
      overflow="visible"
      className={className}
      style={style}
      aria-hidden={hidden || undefined}
      aria-label={label}
      role={label ? 'img' : undefined}
      focusable="false"
      {...(SOLID.has(name) ? { fill: 'currentColor' } : null)}
    >
      {title ? <title>{title}</title> : null}
    </Component>
  )
}
