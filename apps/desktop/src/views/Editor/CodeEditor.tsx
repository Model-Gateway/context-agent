import { useCallback, useEffect, useRef, useState } from 'react'
import {
  acceptCompletion,
  autocompletion,
  startCompletion,
  closeCompletion,
  completionStatus,
  currentCompletions,
  moveCompletionSelection,
  pickedCompletion,
  selectedCompletionIndex,
  setSelectedCompletion,
  type Completion,
} from '@codemirror/autocomplete'
import { history, historyKeymap, isolateHistory, standardKeymap } from '@codemirror/commands'
import { indentUnit, LanguageDescription, LanguageSupport, StreamLanguage, syntaxHighlighting, syntaxTree, type StreamParser, type StringStream } from '@codemirror/language'
import { setDiagnostics, type Diagnostic } from '@codemirror/lint'
import { openSearchPanel, search, searchKeymap } from '@codemirror/search'
import { Compartment, EditorSelection, EditorState, Prec, RangeSet, RangeSetBuilder, StateEffect, StateField, type Extension } from '@codemirror/state'
import { Decoration, drawSelection, dropCursor, EditorView, gutterLineClass, GutterMarker, keymap, lineNumbers, ViewPlugin, type Command, type DecorationSet, type KeyBinding, type ViewUpdate } from '@codemirror/view'
import { tagHighlighter, tags } from '@lezer/highlight'
import { lspDiagnosticIsError, lspDiagnosticIsWarning, type LspDiagnostic } from '../../backend/types'
import { Menu } from '../../components/Menu'
import { isMac, isModKey } from '../../components/platform'
import { keywordsFor, type Language } from '../../markdown/highlighter'
import { lineChangesEqual, TextLines, undoLineChange, type LineChange } from '../../models/lineDiff'
import { useApp, useProjectValue } from '../../state/app'
import { ChangeTracker } from '../../state/changeTracker'
import {
  findSymbols,
  jumpToDefinition,
  languageServerCompletions,
  languageServerHover,
  registerEditorFind,
  registerEditorFocus,
  save,
  scheduleAutoSave,
  scheduleLanguageServerSync,
  useDocumentValue,
  type EditorDocument,
} from '../../state/editor'
import type { ProjectState } from '../../state/project'
import { changeMarks, ChangeMarksLayer, showChanges, type ChangeMarkSnapshot } from './changeMarks'
import {
  bufferDefinitionItem,
  CompletionPanel,
  CompletionSession,
  keywordCompletionItem,
  serverCompletionItem,
  symbolCompletionItem,
  wordCompletionItem,
  type CompletionHost,
  type CompletionItem,
} from './CompletionPanel'
import { createFindPanel } from './EditorFindBar'
import styles from './CodeEditor.module.css'

// Port of apps/macos/ContextAgent/Views/Editor/CodeEditor.swift with
// CodeMirror 6 in place of the `NSTextView`. The colours are the Lezer
// grammars' mapped onto the same tokens as `TreeSitterHighlighter`, the
// Coordinator is `EditorController` below, the marks beside the line numbers
// are changeMarks.tsx, the completion popup is CompletionPanel.tsx.

export interface CodeEditorProps {
  project: ProjectState
  document: EditorDocument
}

/** What the popup draws (`CompletionModel`), published by the controller. */
interface PanelSnapshot {
  view: EditorView
  options: readonly Completion[]
  items: readonly CompletionItem[]
  selectedIndex: number
  prefix: string
  from: number
}

/** The menu of a mark in the gutter. */
interface ChangeMenu {
  change: LineChange
  /** There is another one to go to. */
  several: boolean
  position: { x: number; y: number }
}

/** What the controller hands the view to draw. */
interface EditorOutput {
  panel: (snapshot: PanelSnapshot | null) => void
  marks: (snapshot: ChangeMarkSnapshot | null) => void
  menu: (menu: ChangeMenu) => void
}

/**
 * `CodeEditor` (Views/Editor/CodeEditor.swift): the editable text of one
 * `EditorDocument`. Recreated per document (the Editor gives it the
 * document's path as its key), like the Swift `NSViewRepresentable`.
 */
export function CodeEditor({ project, document }: CodeEditorProps) {
  const hostRef = useRef<HTMLDivElement>(null)
  const controllerRef = useRef<EditorController | null>(null)
  const [panel, setPanel] = useState<PanelSnapshot | null>(null)
  const [marks, setMarks] = useState<ChangeMarkSnapshot | null>(null)
  const [menu, setMenu] = useState<ChangeMenu | null>(null)

  useEffect(() => {
    const host = hostRef.current
    if (!host) return
    const controller = new EditorController(host, project, document, { panel: setPanel, marks: setMarks, menu: setMenu })
    controllerRef.current = controller
    return () => {
      controller.destroy()
      controllerRef.current = null
      setPanel(null)
      setMarks(null)
      setMenu(null)
    }
  }, [project, document])

  const gitStatus = useProjectValue(project, (p) => p.gitStatus, null)
  const hash = useDocumentValue(document, (d) => d.hash, null)
  useEffect(() => controllerRef.current?.followGit(), [project, document, gitStatus, hash])

  const pick = useCallback((index: number) => controllerRef.current?.pick(index), [])
  const openMenu = useCallback((change: LineChange, position: ChangeMenu['position']) => controllerRef.current?.openMenu(change, position), [])

  return (
    <>
      <div ref={hostRef} className={styles.editor} />
      {marks ? <ChangeMarksLayer snapshot={marks} committed={controllerRef.current?.committed ?? null} onOpen={openMenu} /> : null}
      {menu ? (
        <Menu
          open
          onClose={() => setMenu(null)}
          position={menu.position}
          aria-label="Change"
          items={[
            { label: 'Go to next change', icon: 'arrowDown', disabled: !menu.several, onSelect: () => controllerRef.current?.goToChange(menu.change, 1) },
            { label: 'Go to previous change', icon: 'push', disabled: !menu.several, onSelect: () => controllerRef.current?.goToChange(menu.change, -1) },
            { type: 'separator' },
            { label: 'Undo this change', icon: 'discard', onSelect: () => controllerRef.current?.undoChange(menu.change) },
          ]}
        />
      ) : null}
      {panel ? (
        <CompletionPanel view={panel.view} items={panel.items} selectedIndex={panel.selectedIndex} prefix={panel.prefix} from={panel.from} onPick={pick} />
      ) : null}
    </>
  )
}

// MARK: - Languages

/** The CodeMirror package a file gets (the tree-sitter grammar or regex highlighter of the Swift app). */
type LanguageKey =
  | 'rust'
  | 'python'
  | 'javascript'
  | 'jsx'
  | 'typescript'
  | 'tsx'
  | 'go'
  | 'java'
  | 'json'
  | 'markdown'
  | 'yaml'
  | 'html'
  | 'css'
  | 'toml'
  | 'shell'
  | 'swift'
  | 'dotenv'
  | 'diff'

/** `TreeSitterGrammars.name(forPath:language:)`'s counterpart. */
function languageKey(path: string, language: Language): LanguageKey | null {
  const ext = pathExtension(path)
  if (ext === 'java') return 'java'
  if (ext === 'tsx') return 'tsx'
  if (ext === 'jsx') return 'jsx'
  switch (language) {
    case 'rust':
    case 'python':
    case 'javascript':
    case 'typescript':
    case 'go':
    case 'json':
    case 'markdown':
    case 'yaml':
    case 'html':
    case 'css':
    case 'toml':
    case 'shell':
    case 'swift':
    case 'dotenv':
    case 'diff':
      return language
    case 'plain':
      return null
  }
}

/** Starts loading the package a file will need (the Editor calls it while the file is read). */
export function preloadLanguage(path: string, language: Language): void {
  const key = languageKey(path, language)
  if (key !== null) void loadLanguage(key)
}

/** Loaded once per session; the packages are split out of the main bundle. */
const languageLoads = new Map<LanguageKey, Promise<LanguageSupport>>()
const loadedLanguages = new Map<LanguageKey, LanguageSupport>()

function loadLanguage(key: LanguageKey): Promise<LanguageSupport> {
  let load = languageLoads.get(key)
  if (!load) {
    load = importLanguage(key).then((support) => {
      loadedLanguages.set(key, support)
      return support
    })
    languageLoads.set(key, load)
  }
  return load
}

async function importLanguage(key: LanguageKey): Promise<LanguageSupport> {
  switch (key) {
    case 'rust':
      return (await import('@codemirror/lang-rust')).rust()
    case 'python':
      return (await import('@codemirror/lang-python')).python()
    case 'javascript':
      return (await import('@codemirror/lang-javascript')).javascript()
    case 'jsx':
      return (await import('@codemirror/lang-javascript')).javascript({ jsx: true })
    case 'typescript':
      return (await import('@codemirror/lang-javascript')).javascript({ typescript: true })
    case 'tsx':
      return (await import('@codemirror/lang-javascript')).javascript({ typescript: true, jsx: true })
    case 'go':
      return (await import('@codemirror/lang-go')).go()
    case 'java':
      return (await import('@codemirror/lang-java')).java()
    case 'json':
      return (await import('@codemirror/lang-json')).json()
    case 'markdown': {
      // Fenced code is coloured in its own language (tree-sitter's injections).
      const { markdown, markdownLanguage } = await import('@codemirror/lang-markdown')
      return markdown({ base: markdownLanguage, codeLanguages: markdownCodeLanguages() })
    }
    case 'yaml':
      return (await import('@codemirror/lang-yaml')).yaml()
    case 'html':
      return (await import('@codemirror/lang-html')).html()
    case 'css':
      return (await import('@codemirror/lang-css')).css()
    case 'toml':
      return new LanguageSupport(StreamLanguage.define(treeSitterLikeToml((await import('@codemirror/legacy-modes/mode/toml')).toml)))
    case 'shell':
      return new LanguageSupport(StreamLanguage.define(treeSitterLikeShell((await import('@codemirror/legacy-modes/mode/shell')).shell)))
    case 'swift':
      return new LanguageSupport(StreamLanguage.define(treeSitterLikeSwift((await import('@codemirror/legacy-modes/mode/swift')).swift)))
    case 'dotenv':
      return new LanguageSupport(StreamLanguage.define((await import('@codemirror/legacy-modes/mode/properties')).properties))
    case 'diff':
      return new LanguageSupport(StreamLanguage.define((await import('@codemirror/legacy-modes/mode/diff')).diff))
  }
}

interface SwiftState<S> {
  base: S
  /** The previous token was a member access's dot. */
  afterDot: boolean
  /** The last keyword, so the name after `func` is told from the one after `class` or `import`. */
  keyword: string | null
}

/** Words the legacy mode colours as keywords that tree-sitter-swift leaves alone (or calls types). */
const SWIFT_PLAIN_WORDS = new Set(['init', 'new', 'left', 'right', 'none', 'assignment', 'associativity', 'precedence', 'dynamicType', '_'])
const SWIFT_TYPE_WORDS = new Set(['Any', 'AnyObject', 'Type', 'Protocol'])
/** The name after one of these is a type's. */
const SWIFT_TYPE_KEYWORDS = new Set(['class', 'struct', 'enum', 'protocol', 'actor', 'extension', 'typealias', 'associatedtype'])
const SWIFT_KEYWORD_ATTRIBUTES = new Set(['@escaping', '@autoclosure'])

/// The legacy Swift mode re-tokenised the way the macOS editor colours
/// Swift: capitalised names are types unless they are called (`Foo(`), the
/// name after `func` is a function; other names, members and calls stay plain.
function treeSitterLikeSwift<S>(base: StreamParser<S>): StreamParser<SwiftState<S>> {
  // StreamLanguage's own default: a copy of the object with its arrays (the token stack) copied.
  const copyBase = (state: S): S => {
    if (base.copyState) return base.copyState(state)
    if (typeof state !== 'object' || state === null) return state
    const copy: Record<string, unknown> = {}
    for (const [key, value] of Object.entries(state)) copy[key] = Array.isArray(value) ? value.slice() : value
    return copy as S
  }
  const typeOrPlain = (stream: StringStream, name: string): string | null =>
    /^[A-Z]/.test(name) && !stream.match(/^\s*\(/, false) ? 'typeName' : null
  return {
    name: 'swift',
    startState: (indent) => ({ base: base.startState ? base.startState(indent) : ({} as S), afterDot: false, keyword: null }),
    copyState: (state) => ({ base: copyBase(state.base), afterDot: state.afterDot, keyword: state.keyword }),
    indent: base.indent ? (state, textAfter, context) => base.indent?.(state.base, textAfter, context) ?? null : undefined,
    languageData: base.languageData,
    token(stream, state) {
      const afterDot = state.afterDot
      state.afterDot = false
      const style = base.token(stream, state.base)
      const text = stream.current()
      switch (style) {
        case 'property':
          // `.name`: the dot alone now, the name on the next call.
          if (text.length > 1) stream.backUp(text.length - 1)
          state.afterDot = true
          return 'punctuation'
        case 'variable':
        case 'keyword':
        case 'atom':
        case 'type':
        case 'def': {
          if (afterDot) return typeOrPlain(stream, text.replace(/`/g, ''))
          if (style === 'keyword') {
            state.keyword = text
            if (SWIFT_TYPE_WORDS.has(text)) return 'typeName'
            return SWIFT_PLAIN_WORDS.has(text) ? null : 'keyword'
          }
          if (style === 'atom') return text === '_' ? null : 'keyword'
          if (style === 'type') return 'typeName'
          if (style === 'def') {
            if (state.keyword === 'func') return 'variableName.function'
            return state.keyword !== null && SWIFT_TYPE_KEYWORDS.has(state.keyword) ? 'typeName' : null
          }
          return typeOrPlain(stream, text)
        }
        case 'attribute':
          return SWIFT_KEYWORD_ATTRIBUTES.has(text) ? 'keyword' : 'attribute'
        default:
          return style ?? null
      }
    },
  }
}

/** The fields of the legacy TOML mode's state that the wrapper reads. */
interface LegacyTomlState {
  inString?: boolean
  inArray?: number
  lhs?: boolean
}

interface TomlState {
  base: unknown
  /** Inside a `[table]` / `[[array]]` header: 0 outside, 1 after the brackets, 2 after the name. */
  header: 0 | 1 | 2
}

/// The legacy TOML mode re-tokenised like tree-sitter-toml's queries: a
/// table header's name is a type with plain brackets (the legacy mode
/// colours the whole header as an atom), a date is a special string, keys
/// keep the property colour.
function treeSitterLikeToml(base: StreamParser<unknown>): StreamParser<TomlState> {
  return {
    name: 'toml',
    startState: (indent) => ({ base: base.startState ? base.startState(indent) : {}, header: 0 }),
    copyState: (state) => ({ base: { ...(state.base as LegacyTomlState) }, header: state.header }),
    languageData: base.languageData,
    token(stream, state) {
      if (stream.sol()) state.header = 0
      const legacy = state.base as LegacyTomlState
      const top = legacy.inString !== true && (legacy.inArray ?? 0) === 0
      if (state.header === 0 && top && (stream.sol() || legacy.lhs !== false) && stream.match(/^\s*\[\[?/)) {
        state.header = 1
        return null
      }
      if (state.header === 1) {
        if (stream.match(/^[^\]#]+/)) {
          state.header = 2
          return 'typeName'
        }
        state.header = 2
      }
      if (state.header === 2) {
        if (stream.match(/^\]\]?/)) return null
        state.header = 0
      }
      const style = base.token(stream, state.base)
      if (style === 'atom' && /^\d/.test(stream.current())) return 'string'
      return style
    },
  }
}

interface ShellState {
  base: unknown
  /** The next word is a command name (line start, after `;` `|` `&` `(` or `then` / `do` …). */
  commandPosition: boolean
  /** The previous line ended with a backslash: this one continues its command. */
  continued: boolean
  /** Inside `NAME=value` before a command: the value is not the command. */
  inAssignment: boolean
}

const SHELL_KEYWORDS = new Set(['if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'until', 'do', 'done', 'case', 'esac', 'in', 'function', 'select', 'time', '!', '{', '}'])
/** Keywords after which a command follows. */
const SHELL_COMMAND_KEYWORDS = new Set(['if', 'then', 'else', 'elif', 'while', 'until', 'do', 'time', '!', '{'])
const SHELL_DECLARATIONS = new Set(['export', 'local', 'declare', 'readonly', 'typeset', 'unset'])
/** After these a command follows (`)` ends a `case` pattern). */
const SHELL_SEPARATORS = new Set([';', '|', '&', '(', ')', '{', '`'])

/// The legacy shell mode re-tokenised like tree-sitter-bash's queries: the
/// command name of every command is a function (not only the legacy list of
/// well-known commands, and those only in command position), flags and
/// other arguments are plain, `$NAME` and assignment names are properties
/// (the key colour), declaration commands are keywords.
function treeSitterLikeShell(base: StreamParser<unknown>): StreamParser<ShellState> {
  const atTop = (state: ShellState) => ((state.base as { tokens?: unknown[] }).tokens?.length ?? 0) === 0
  return {
    name: 'shell',
    startState: (indent) => ({ base: base.startState ? base.startState(indent) : {}, commandPosition: true, continued: false, inAssignment: false }),
    copyState: (state) => {
      const legacy = state.base as { tokens?: unknown[] }
      return { ...state, base: { ...legacy, tokens: legacy.tokens ? legacy.tokens.slice() : [] } }
    },
    languageData: base.languageData,
    token(stream, state) {
      if (stream.sol()) {
        if (!state.continued && atTop(state)) state.commandPosition = true
        state.continued = false
        state.inAssignment = false
      }
      if (atTop(state)) {
        if (stream.eatSpace()) {
          state.inAssignment = false
          return null
        }
        if (state.commandPosition && !state.inAssignment) {
          const assignment = stream.match(/^[A-Za-z_]\w*(?=\+?=)/)
          if (assignment) {
            state.inAssignment = true
            return 'propertyName'
          }
          const word = stream.match(/^[^\s;|&()<>'"`$#\\]+/)
          if (word) {
            const text = stream.current()
            if (SHELL_KEYWORDS.has(text)) {
              state.commandPosition = SHELL_COMMAND_KEYWORDS.has(text)
              return 'keyword'
            }
            state.commandPosition = false
            if (SHELL_DECLARATIONS.has(text)) return 'keyword'
            if (/^\d+$/.test(text)) return 'number'
            // A flag, a test bracket or a `case` pattern (`*)`, `-h|--help)`) is not a command.
            if (text.startsWith('-') || text === '[' || text === '[[' || stream.match(/^\s*[)|]/, false)) return null
            return 'variableName.function'
          }
        }
      }
      const style = base.token(stream, state.base)
      const text = stream.current()
      if (stream.eol() && /\\$/.test(stream.string)) state.continued = true
      if (atTop(state) && style === null && SHELL_SEPARATORS.has(text)) {
        state.commandPosition = true
        state.inAssignment = false
        return null
      }
      switch (style) {
        case 'builtin':
        case 'attribute':
          return null
        case 'def':
          return 'propertyName'
        case 'keyword':
          if (SHELL_COMMAND_KEYWORDS.has(text)) state.commandPosition = true
          return 'keyword'
        default:
          return style ?? null
      }
    },
  }
}

let codeLanguagesCache: LanguageDescription[] | null = null

/** The languages a Markdown fence may name (`TreeSitterGrammars.aliases`). */
function markdownCodeLanguages(): LanguageDescription[] {
  if (codeLanguagesCache) return codeLanguagesCache
  const entries: Array<[LanguageKey, string[]]> = [
    ['rust', ['rs']],
    ['python', ['py', 'python3']],
    ['javascript', ['js', 'mjs', 'cjs', 'node']],
    ['jsx', []],
    ['typescript', ['ts']],
    ['tsx', []],
    ['go', ['golang']],
    ['java', []],
    ['json', ['jsonc', 'json5']],
    ['yaml', ['yml']],
    ['html', ['htm', 'xml', 'svg', 'xhtml']],
    ['css', ['scss', 'less']],
    ['toml', []],
    ['shell', ['sh', 'bash', 'zsh', 'console', 'fish']],
    ['swift', []],
    ['dotenv', ['env']],
    ['diff', ['patch']],
  ]
  codeLanguagesCache = entries.map(([key, alias]) => LanguageDescription.of({ name: key, alias, load: () => loadLanguage(key) }))
  return codeLanguagesCache
}

/** What every language colours alike; the classes are styled in CodeEditor.module.css. */
const COMMON_TOKENS = [
  { tag: tags.comment, class: 'ctx-tok-comment' },
  {
    tag: [tags.string, tags.character, tags.escape, tags.regexp, tags.attributeValue, tags.url, tags.link, tags.monospace],
    class: 'ctx-tok-string',
  },
  {
    tag: [tags.keyword, tags.bool, tags.null, tags.atom, tags.self, tags.tagName, tags.heading, tags.standard(tags.variableName)],
    class: 'ctx-tok-keyword',
  },
  { tag: tags.number, class: 'ctx-tok-number' },
  // Not `namespace`: Rust's lower-case path segments (`std::`) stay plain.
  { tag: [tags.typeName, tags.className], class: 'ctx-tok-type' },
  { tag: tags.inserted, class: 'ctx-tok-diff-added' },
  { tag: tags.deleted, class: 'ctx-tok-diff-removed' },
]

/** The top nodes of the programming languages' grammars. */
const PROGRAM_NODES = new Set(['Script', 'SourceFile', 'Program'])

/** Markup, data and shell: keys and commands are what there is to tell apart. */
const markupHighlighter = tagHighlighter(
  [
    ...COMMON_TOKENS,
    { tag: [tags.function(tags.variableName), tags.function(tags.propertyName), tags.macroName], class: 'ctx-tok-function' },
    { tag: [tags.propertyName, tags.attributeName, tags.labelName, tags.meta], class: 'ctx-tok-key' },
  ],
  { scope: (node) => !PROGRAM_NODES.has(node.name) },
)

/// In a programming language colour is for keywords, literals, types and the
/// names of functions where they are defined. Calls and properties, most of
/// any code, stay in the text's colour (`TreeSitterHighlighter.codeKind`).
const programHighlighter = tagHighlighter(
  [
    ...COMMON_TOKENS,
    { tag: [tags.function(tags.definition(tags.variableName)), tags.macroName], class: 'ctx-tok-function' },
    { tag: [tags.attributeName, tags.meta], class: 'ctx-tok-key' },
  ],
  { scope: (node) => PROGRAM_NODES.has(node.name) },
)

// MARK: - Naming conventions

/// What the macOS editor's grammars tell by a name or its place and the
/// Lezer ones leave plain: a capitalised identifier is a type or constructor
/// (`PRODUCTS`, `None`, `Math`), also where it is called; JavaScript's
/// `console` / `window` / `document` / `module` / `arguments` are keywords; a
/// method's name and a variable that holds a function are function
/// definitions; an escape has its string's colour; Rust's `!` inside a macro's
/// arguments, Go's pointer `*` and a Markdown heading's `#` marks are plain.
const JAVASCRIPT_NAMES = new Set(['VariableName', 'VariableDefinition', 'PropertyDefinition', 'PrivatePropertyDefinition'])
const CONVENTION_NODES: Partial<Record<LanguageKey, ReadonlySet<string>>> = {
  markdown: new Set(['HeaderMark']),
  python: new Set(['VariableName', 'Escape']),
  javascript: JAVASCRIPT_NAMES,
  jsx: JAVASCRIPT_NAMES,
  typescript: JAVASCRIPT_NAMES,
  tsx: JAVASCRIPT_NAMES,
  rust: new Set(['Identifier', 'ScopeIdentifier', 'BoundIdentifier', 'Escape', '!']),
  go: new Set(['FieldName', '*']),
  java: new Set(['Identifier', 'Definition']),
}
const JAVASCRIPT_BUILTINS = new Set(['arguments', 'module', 'console', 'window', 'document'])
/** Parents whose identifier child is a function's or macro's name, with its own colour. */
const DEFINITION_PARENTS = new Set(['FunctionItem', 'FunctionDeclaration', 'FunctionDefinition', 'MacroInvocation'])
const typeMark = Decoration.mark({ class: 'ctx-tok-type' })
const keywordMark = Decoration.mark({ class: 'ctx-tok-keyword' })
const functionMark = Decoration.mark({ class: 'ctx-tok-function' })
const stringMark = Decoration.mark({ class: 'ctx-tok-string' })
const plainMark = Decoration.mark({ class: 'ctx-tok-plain' })

type SyntaxNode = ReturnType<typeof syntaxTree>['topNode']

/** Whether the name at `node` is that of a method, or of a variable or property a function is put in. */
function namesFunction(node: SyntaxNode): boolean {
  const parent = node.parent
  switch (parent?.name) {
    case 'MethodDeclaration':
    case 'MethodDecl':
      return true
    case 'Property':
      if (parent.getChild('ParamList')) return true
      break
    case 'VariableDeclaration':
    case 'PropertyDeclaration':
      break
    default:
      return false
  }
  let value = node.nextSibling
  while (value && (value.name === 'TypeAnnotation' || value.name === 'Equals' || value.name === ':')) value = value.nextSibling
  return value?.name === 'ArrowFunction' || value?.name === 'FunctionExpression'
}

function namingConventions(language: () => LanguageKey | null): Extension {
  const build = (view: EditorView): DecorationSet => {
    const key = language()
    const names = key !== null ? CONVENTION_NODES[key] : undefined
    const builder = new RangeSetBuilder<Decoration>()
    if (!names) return builder.finish()
    const tree = syntaxTree(view.state)
    for (const { from, to } of view.visibleRanges) {
      tree.iterate({
        from,
        to,
        enter: (node) => {
          if (!names.has(node.name)) return
          // One token only: error recovery can stretch a node over a stray
          // word and the lines after it, which must keep their own colours.
          if (node.to - node.from > 128) return
          const text = view.state.sliceDoc(node.from, node.to)
          if (node.name === 'HeaderMark') {
            if (/^#{1,6}$/.test(text)) builder.add(node.from, node.to, plainMark)
            return false
          }
          if (node.name === 'Escape' || node.name === '!' || node.name === '*') {
            if (node.name === 'Escape') builder.add(node.from, node.to, stringMark)
            else if (node.node.parent?.name !== 'MacroInvocation') builder.add(node.from, node.to, plainMark)
            return
          }
          if (!/^#?[A-Za-z_$][\w$]*$/.test(text)) return
          if (namesFunction(node.node)) {
            builder.add(node.from, node.to, functionMark)
            return
          }
          if (node.name === 'FieldName' || node.name.endsWith('PropertyDefinition')) return
          const parent = node.node.parent
          if (parent && DEFINITION_PARENTS.has(parent.name)) return
          const first = text.charCodeAt(0)
          if (first >= 0x41 && first <= 0x5a) builder.add(node.from, node.to, typeMark)
          else if (names === JAVASCRIPT_NAMES && JAVASCRIPT_BUILTINS.has(text)) builder.add(node.from, node.to, keywordMark)
        },
      })
    }
    return builder.finish()
  }
  // Above the syntax highlighter's Prec.high, so these marks are the inner
  // elements and their colour wins where they overlap a highlighted range.
  const plugin = ViewPlugin.fromClass(
    class {
      decorations: DecorationSet
      constructor(view: EditorView) {
        this.decorations = build(view)
      }
      update(update: ViewUpdate) {
        if (update.docChanged || update.viewportChanged || syntaxTree(update.state) !== syntaxTree(update.startState)) {
          this.decorations = build(update.view)
        }
      }
    },
    { decorations: (value) => value.decorations },
  )
  return Prec.highest(plugin)
}

// MARK: - Current line

const currentLine = Decoration.line({ class: 'ctx-current-line' })
const currentLineNumber = new (class extends GutterMarker {
  override elementClass = 'ctx-current-line'
})()

/** The band behind the line the caret is on, across the gutter; none while text is selected. */
const currentLineBand: Extension = [
  EditorView.decorations.compute(['selection', 'doc'], (state) => {
    const { empty, head } = state.selection.main
    return empty ? Decoration.set(currentLine.range(state.doc.lineAt(head).from)) : Decoration.none
  }),
  gutterLineClass.compute(['selection', 'doc'], (state) => {
    const { empty, head } = state.selection.main
    return empty ? RangeSet.of(currentLineNumber.range(state.doc.lineAt(head).from)) : RangeSet.empty
  }),
]

// MARK: - Find indicator

const flashMark = Decoration.mark({ class: 'ctx-find-flash' })
const setFlash = StateEffect.define<{ from: number; to: number } | null>()

/** The flash over a match that was just opened. */
const flashField = StateField.define<DecorationSet>({
  create: () => Decoration.none,
  update(value, tr) {
    if (tr.docChanged) return Decoration.none
    for (const effect of tr.effects) if (effect.is(setFlash)) return effect.value ? Decoration.set(flashMark.range(effect.value.from, effect.value.to)) : Decoration.none
    return value
  },
  provide: (field) => EditorView.decorations.from(field),
})

// MARK: - Typed character (shouldChangeTextIn)

/// The single character the last edit typed (`typedIdentifierCharacter` /
/// `typedTrigger` are derived from it), null after any other change.
const lastTypedField = StateField.define<string | null>({
  create: () => null,
  update(value, tr) {
    if (!tr.docChanged) return value
    if (!tr.isUserEvent('input.type')) return null
    const typed: { text: string | null; count: number } = { text: null, count: 0 }
    tr.changes.iterChanges((_fromA, _toA, _fromB, _toB, inserted) => {
      typed.count += 1
      typed.text = inserted.length === 1 && inserted.lines === 1 ? inserted.toString() : null
    })
    return typed.count === 1 ? typed.text : null
  },
})

// MARK: - Keys

/** The find bar's keys (NSTextView `usesFindBar`): find, next / previous, close. */
const FIND_KEYS = new Set(['Mod-f', 'F3', 'Mod-g', 'Escape'])
/** Undo / redo (`allowsUndo`), without CodeMirror's selection-history keys. */
const UNDO_KEYS = new Set(['Mod-u', 'Alt-u'])

/** ↑ ↓ ⏎ ⇥ Esc while the popup is up (`textView(_:doCommandBy:)`'s first switch). */
const completionKeys: KeyBinding[] = [
  { key: 'ArrowDown', run: moveCompletionSelection(true) },
  { key: 'ArrowUp', run: moveCompletionSelection(false) },
  { key: 'Enter', run: acceptCompletion },
  { key: 'Tab', run: acceptCompletion },
  { key: 'Escape', run: closeCompletion },
]

/** ⏎: a newline with the current line's indentation (`currentLineIndent()`). */
const insertNewlineKeepingIndent: Command = (view) => {
  const { state } = view
  if (state.readOnly) return false
  view.dispatch(
    state.changeByRange((range) => {
      const line = state.doc.lineAt(range.from)
      const indent = /^[ \t]*/.exec(line.text)?.[0] ?? ''
      return {
        changes: { from: range.from, to: range.to, insert: state.lineBreak + indent },
        range: EditorSelection.cursor(range.from + 1 + indent.length),
      }
    }),
    { scrollIntoView: true, userEvent: 'input' },
  )
  return true
}

// MARK: - Controller (`CodeEditor.Coordinator`)

const SYMBOL_LOOKUP_DELAY_MS = 250
/** The width of a digit of the line numbers: 12.5 px Geist Mono. */
const DIGIT_WIDTH = 7.5
/** The numbers' trailing edge; five digits fit before it moves. */
const NUMBER_EDGE = 44
/** Longer than `ctx-find-flash` runs. */
const FLASH_MS = 1000
/** A commit made in a terminal is looked for at most this often. */
const GIT_LOOK_MS = 2000

/** `definitionPattern`: `fn name`, `class Name`, `let name`, … with their modifiers. */
const DEFINITION_PATTERN = new RegExp(
  '^[ \\t]*' +
    '(?:(?:pub(?:\\([^)]*\\))?|async|static|final|export|default|private|public|protected|abstract|const|unsafe|extern|override|open|fileprivate|internal|mutating|lazy|inline)\\s+)*' +
    '(fn|func|function|def|class|struct|enum|trait|interface|protocol|extension|impl|type|typealias|let|var|const|val|mod|module|namespace|macro_rules!)' +
    '\\s+([A-Za-z_][A-Za-z0-9_]*)',
  'gm',
)

/**
 * The Coordinator of `CodeEditor`: owns the `EditorView`, takes the
 * document's text over when it is replaced from outside (`revision`),
 * feeds edits back (`document.edited`), schedules `lsp/change` and auto
 * save, underlines diagnostics, tracks the caret for the status bar, marks
 * what changed since the last commit and drives the completion popup.
 */
class EditorController {
  readonly view: EditorView
  private readonly host: HTMLElement
  private readonly project: ProjectState
  private readonly document: EditorDocument
  private readonly output: EditorOutput
  private readonly tracker: ChangeTracker
  private readonly session: CompletionSession
  private readonly editable = new Compartment()
  private readonly languageCompartment = new Compartment()
  private readonly cleanup: (() => void)[]
  private destroyed = false
  /** The view has its place: a line that was asked for, where it was left, or the start. */
  private placed = false

  private appliedRevision: number
  private appliedDiagnostics: LspDiagnostic[] = []
  private appliedTruncated: boolean
  private appliedLanguage: LanguageKey | null
  private numberEdge = 0
  /** Where the text is scrolled to; by the time `destroy` runs it is out of the page and says 0. */
  private scroll = { scrollTop: 0, scrollLeft: 0 }
  private lastGitLook = 0
  private flashTimer: ReturnType<typeof setTimeout> | null = null
  private panel: PanelSnapshot | null = null
  private revealQueued = false

  private symbolTimer: ReturnType<typeof setTimeout> | null = null
  private symbolGeneration = 0
  private lastSymbolWord: string | null = null

  /** Identifiers and definitions in the buffer for completion, rebuilt at most once a second. */
  private bufferWords = new Set<string>()
  private bufferDefinitions: CompletionItem[] = []
  private bufferScanStamp = 0
  private bufferScanDirty = true

  constructor(host: HTMLElement, project: ProjectState, document: EditorDocument, output: EditorOutput) {
    this.host = host
    this.project = project
    this.document = document
    this.output = output
    this.session = new CompletionSession(this.completionHost())
    this.tracker = new ChangeTracker(document, () => {
      if (!this.destroyed) showChanges(this.view, this.tracker.changes)
    })
    this.appliedRevision = document.revision
    this.appliedTruncated = document.truncated
    this.appliedLanguage = languageKey(document.path, document.language)
    this.updateNumberEdge(document.text.split('\n').length)
    this.view = new EditorView({ parent: host, state: this.createState(document.text, null) })
    this.applyLanguage()
    this.applyDiagnostics(document.diagnostics)
    // Looked up again where the cursor lands.
    if (document.cursorSymbol !== null || document.cursorHover !== null) {
      document.update((d) => {
        d.cursorSymbol = null
        d.cursorHover = null
      })
    }
    const onWindowFocus = () => this.lookAtGit()
    window.addEventListener('focus', onWindowFocus)
    const { scrollDOM } = this.view
    scrollDOM.addEventListener('scroll', () => (this.scroll = { scrollTop: scrollDOM.scrollTop, scrollLeft: scrollDOM.scrollLeft }), { passive: true })
    this.cleanup = [
      () => window.removeEventListener('focus', onWindowFocus),
      document.subscribe(() => this.documentChanged()),
      registerEditorFocus(() => this.view.focus()),
      // ⌘F / Ctrl+F anywhere on the Editor tab: the text takes the focus and
      // the find bar opens over it (with the selection as its query).
      registerEditorFind(() => {
        this.view.focus()
        openSearchPanel(this.view)
      }),
    ]
    requestAnimationFrame(() => {
      if (this.destroyed) return
      this.view.focus()
      this.takePlace()
    })
  }

  destroy(): void {
    if (this.placed) {
      this.document.place = { selection: this.view.state.selection.toJSON(), ...this.scroll }
    }
    this.destroyed = true
    for (const undo of this.cleanup) undo()
    this.tracker.dispose()
    this.session.dismiss()
    this.symbolGeneration += 1
    if (this.symbolTimer !== null) clearTimeout(this.symbolTimer)
    if (this.flashTimer !== null) clearTimeout(this.flashTimer)
    this.view.destroy()
  }

  /** The committed text the marks compare with. */
  get committed(): TextLines | null {
    return this.tracker.committed?.lines ?? null
  }

  /** A click on a popup row: select it and insert it. */
  pick(index: number): void {
    this.view.dispatch({ effects: setSelectedCompletion(index) })
    acceptCompletion(this.view)
    this.view.focus()
  }

  // MARK: State

  private createState(text: string, caret: number | null): EditorState {
    const truncated = this.document.truncated
    const state = EditorState.create({
      doc: text,
      extensions: [
        // Keep the file's line endings: CRLF files stay CRLF on save.
        EditorState.lineSeparator.of(text.includes('\r\n') ? '\r\n' : '\n'),
        EditorView.clipboardInputFilter.of((input, current) => input.replace(/\r\n|\r|\n/g, current.lineBreak)),
        lineNumbers(),
        changeMarks(this.output.marks),
        currentLineBand,
        flashField,
        history(),
        drawSelection(),
        dropCursor(),
        EditorState.tabSize.of(4),
        indentUnit.of(this.document.indentUnit),
        this.languageCompartment.of(this.appliedLanguage !== null ? (loadedLanguages.get(this.appliedLanguage) ?? []) : []),
        syntaxHighlighting(markupHighlighter),
        syntaxHighlighting(programHighlighter),
        namingConventions(() => this.appliedLanguage),
        this.editable.of(this.editableExtension(truncated)),
        search({ top: true, createPanel: createFindPanel }),
        autocompletion({
          override: [this.session.source],
          activateOnTyping: true,
          activateOnTypingDelay: 0,
          interactionDelay: 0,
          defaultKeymap: false,
          icons: false,
          closeOnBlur: true,
          maxRenderedOptions: 80,
          selectOnOpen: true,
        }),
        Prec.highest(keymap.of(completionKeys)),
        keymap.of([
          { key: 'Enter', run: insertNewlineKeepingIndent },
          { key: 'Tab', run: (view) => this.insertIndent(view) },
          { key: 'Mod-s', run: () => this.saveDocument(), preventDefault: true },
          ...searchKeymap.filter((binding) => binding.key !== undefined && FIND_KEYS.has(binding.key)),
          ...historyKeymap.filter((binding) => binding.key === undefined || !UNDO_KEYS.has(binding.key)),
          ...standardKeymap,
          // Ask for the popup: Ctrl+Space, and on macOS Esc (NSTextView's
          // `cancelOperation:` → `complete:`) once the find bar is closed.
          { key: 'Ctrl-Space', run: (view) => this.requestCompletion(view), preventDefault: true },
          ...(isMac ? [{ key: 'Escape', run: (view: EditorView) => this.requestCompletion(view) }] : []),
        ]),
        lastTypedField,
        EditorView.contentAttributes.of({ spellcheck: 'false', autocorrect: 'off', autocapitalize: 'off', 'aria-label': this.document.name }),
        EditorView.domEventHandlers({
          mousedown: (event, view) => this.mouseDown(event, view),
          focus: () => this.lookAtGit(),
        }),
        EditorView.updateListener.of((update) => this.updated(update)),
      ],
    })
    if (caret === null) return state
    return state.update({ selection: { anchor: Math.min(caret, state.doc.length) } }).state
  }

  /// `isEditable = !document.truncated`: a truncated read stays focusable
  /// and selectable (find, copy), it only refuses edits.
  private editableExtension(truncated: boolean): Extension {
    return EditorState.readOnly.of(truncated)
  }

  /** The language package arrives (or was loaded already): colour the text with it. */
  private applyLanguage(): void {
    const key = this.appliedLanguage
    if (key === null || loadedLanguages.has(key)) return
    void loadLanguage(key).then((support) => {
      if (this.destroyed || this.appliedLanguage !== key) return
      this.view.dispatch({ effects: this.languageCompartment.reconfigure(support) })
    })
  }

  /** `updateNSView`: the document changed from outside the text view. */
  private documentChanged(): void {
    const document = this.document
    if (this.appliedRevision !== document.revision) {
      this.appliedRevision = document.revision
      this.replaceText(document.text)
    }
    if (this.appliedTruncated !== document.truncated) {
      this.appliedTruncated = document.truncated
      this.view.dispatch({ effects: this.editable.reconfigure(this.editableExtension(document.truncated)) })
    }
    const key = languageKey(document.path, document.language)
    if (key !== this.appliedLanguage) {
      this.appliedLanguage = key
      this.view.dispatch({ effects: this.languageCompartment.reconfigure(key !== null ? (loadedLanguages.get(key) ?? []) : []) })
      this.applyLanguage()
    }
    if (this.appliedDiagnostics !== document.diagnostics) this.applyDiagnostics(document.diagnostics)
    if (document.pendingLine !== null && !this.revealQueued) {
      this.revealQueued = true
      requestAnimationFrame(() => {
        this.revealQueued = false
        if (!this.destroyed && this.placed) this.revealPendingLine()
      })
    }
  }

  /// `replaceText(_:)`: the buffer takes the document's text (a load or a
  /// reload); the undo history starts over and the caret keeps its offset.
  private replaceText(text: string): void {
    const caret = this.view.state.selection.main.head
    const scroll = this.view.scrollSnapshot()
    this.view.setState(this.createState(text, caret))
    this.view.dispatch({ effects: scroll })
    this.bufferScanDirty = true
    this.updateNumberEdge(this.view.state.doc.lines)
    this.tracker.textChanged({ wait: false })
    showChanges(this.view, this.tracker.changes)
    this.applyDiagnostics(this.document.diagnostics)
    this.updateCursor()
    this.lastSymbolWord = null
    this.scheduleSymbolLookup()
  }

  /** The line that was asked for, else where the document was left, else the start of the text. */
  private takePlace(): void {
    this.placed = true
    const { document, view } = this
    const place = document.place
    document.place = null
    if (document.pendingLine !== null) {
      this.revealPendingLine()
      return
    }
    if (place) {
      const selection = restoredSelection(place.selection, view.state.doc.length)
      if (selection) view.dispatch({ selection })
      // Asks for a layout: until then the text has no height to scroll in.
      view.coordsAtPos(0)
      view.scrollDOM.scrollTo(place.scrollLeft, place.scrollTop)
    }
    this.updateCursor()
    this.scheduleSymbolLookup()
  }

  /// `revealPendingLine()`: the caret to the start of the line, scrolled to
  /// the middle; with a pending selection (a Find in Files match) that range
  /// of the line, as far as the line still holds it, is selected and flashes.
  private revealPendingLine(): void {
    const line = this.document.pendingLine
    if (line === null) return
    const match = this.document.pendingSelection
    this.document.pendingLine = null
    this.document.pendingSelection = null
    const doc = this.view.state.doc
    const target = doc.line(Math.max(1, Math.min(line, doc.lines)))
    const from = Math.min(target.from + Math.max(0, (match?.column ?? 1) - 1), target.to)
    const to = Math.min(from + (match?.length ?? 0), target.to)
    const range = EditorSelection.range(from, to)
    this.view.scrollDOM.scrollLeft = 0
    this.view.dispatch({
      selection: EditorSelection.create([range]),
      effects: [EditorView.scrollIntoView(range, { y: 'center', x: 'nearest' }), setFlash.of(to > from ? { from, to } : null)],
    })
    if (to > from) {
      if (this.flashTimer !== null) clearTimeout(this.flashTimer)
      this.flashTimer = setTimeout(() => {
        this.flashTimer = null
        this.view.dispatch({ effects: setFlash.of(null) })
      }, FLASH_MS)
    }
    this.view.focus()
    this.updateCursor()
  }

  // MARK: Changes since the last commit

  /** The project's git status or the file on disk changed. */
  followGit(): void {
    this.tracker.follow(this.project)
  }

  /// A commit made in a terminal only shows when asked for: when the window
  /// or the text gets the focus back.
  private lookAtGit(): void {
    if (!this.project.isGitRepository || Date.now() - this.lastGitLook <= GIT_LOOK_MS) return
    this.lastGitLook = Date.now()
    useApp.getState().scheduleGitRefresh(this.project)
  }

  openMenu(clicked: LineChange, position: { x: number; y: number }): void {
    // Right after a keystroke the marks may lag behind the text.
    this.tracker.compareNow()
    const changes = this.tracker.changes
    const change =
      changes.find((candidate) => lineChangesEqual([candidate], [clicked])) ??
      changes.find(({ lines }) => lines.start < clicked.lines.end && clicked.lines.start < lines.end)
    if (change) this.output.menu({ change, several: changes.length > 1, position })
  }

  /** The next or previous one, around the ends of the file. */
  goToChange(from: LineChange, step: 1 | -1): void {
    this.tracker.compareNow()
    const changes = this.tracker.changes
    const index = changes.findIndex((candidate) => lineChangesEqual([candidate], [from]))
    const next = index < 0 ? undefined : changes[(index + step + changes.length) % changes.length]
    if (!next) return
    this.document.pendingLine = next.lines.start + 1
    this.revealPendingLine()
  }

  /** Puts the committed lines back; undo brings the change back. */
  undoChange(change: LineChange): void {
    this.tracker.compareNow()
    const committed = this.committed
    const { state } = this.view
    // The text may have been replaced while the menu was open.
    if (committed === null || state.readOnly || !this.tracker.changes.some((candidate) => lineChangesEqual([candidate], [change]))) return
    const text = this.document.text
    const edit = undoLineChange(change, new TextLines(text), committed)
    // CodeMirror counts any line break as one character.
    const position = (offset: number) => (state.lineBreak === '\r\n' ? offset - text.slice(0, offset).split('\r\n').length + 1 : offset)
    const from = position(edit.from)
    this.view.dispatch({
      changes: { from, to: position(edit.to), insert: edit.insert },
      selection: { anchor: from },
      annotations: isolateHistory.of('full'),
      scrollIntoView: true,
    })
    this.tracker.compareNow()
    this.view.focus()
  }

  // MARK: Edits (textDidChange / textViewDidChangeSelection)

  private updated(update: ViewUpdate): void {
    if (update.docChanged) {
      this.document.edited(update.state.sliceDoc())
      this.bufferScanDirty = true
      this.updateNumberEdge(update.state.doc.lines)
      const before = update.startState.doc
      let start = before.length
      update.changes.iterChangedRanges((from) => (start = Math.min(start, from)))
      this.tracker.textChanged({ line: before.lineAt(start).number - 1, inserted: update.state.doc.lines - before.lines })
      scheduleLanguageServerSync(this.document, this.project)
      scheduleAutoSave(this.document, this.project)
    }
    if (update.docChanged || update.selectionSet) {
      this.updateCursor()
      this.scheduleSymbolLookup()
    }
    this.publishCompletion(update.state)
  }

  /** ⇥: the file's indent unit in place of the selection. */
  private insertIndent(view: EditorView): boolean {
    if (view.state.readOnly) return false
    view.dispatch(view.state.replaceSelection(this.document.indentUnit), { scrollIntoView: true, userEvent: 'input' })
    return true
  }

  /** Opens the completion popup at the caret on request (with no word typed, keywords and definitions). */
  private requestCompletion(view: EditorView): boolean {
    if (!view.state.selection.main.empty) return false
    this.session.request()
    return startCompletion(view)
  }

  /** ⌘S / Ctrl+S (`saveSelectedDocument`). */
  private saveDocument(): boolean {
    if (this.document.isDirty) void save(this.document, this.project)
    return true
  }

  /** `CodeTextView.mouseDown`: ⌘-click / Ctrl-click opens the definition of the identifier under the pointer. */
  private mouseDown(event: MouseEvent, view: EditorView): boolean {
    if (event.button !== 0 || !isModKey(event)) return false
    const pos = view.posAtCoords({ x: event.clientX, y: event.clientY })
    if (pos === null || pos >= view.state.doc.length) return false
    event.preventDefault()
    this.jumpToDefinition(pos)
    return true
  }

  // MARK: Gutter

  private updateNumberEdge(lines: number): void {
    const edge = Math.max(NUMBER_EDGE, Math.ceil(String(lines).length * DIGIT_WIDTH) + 6)
    if (edge === this.numberEdge) return
    this.numberEdge = edge
    this.host.style.setProperty('--number-edge', `${edge}px`)
  }

  // MARK: Diagnostics

  /** `applyDiagnostics(_:)`: dotted underlines in the severity's colour; the message is the tooltip. */
  private applyDiagnostics(diagnostics: LspDiagnostic[]): void {
    this.appliedDiagnostics = diagnostics
    const doc = this.view.state.doc
    const length = doc.length
    const list: Diagnostic[] = []
    for (const diagnostic of diagnostics) {
      const start = Math.min(length, this.lineStart(diagnostic.line + 1) + diagnostic.character)
      let end = Math.min(length, this.lineStart(diagnostic.end_line + 1) + diagnostic.end_character)
      if (end <= start) end = Math.min(length, start + 1)
      if (end <= start) continue
      list.push({
        from: start,
        to: end,
        severity: lspDiagnosticIsError(diagnostic) ? 'error' : lspDiagnosticIsWarning(diagnostic) ? 'warning' : 'info',
        message: diagnostic.source != null ? `${diagnostic.source}: ${diagnostic.message}` : diagnostic.message,
      })
    }
    this.view.dispatch(setDiagnostics(this.view.state, list))
  }

  /** `LineNumberRuler.characterIndex(ofLine:)`: first character of a 1-based line (the last line's past the end). */
  private lineStart(line: number): number {
    const doc = this.view.state.doc
    return doc.line(Math.max(1, Math.min(line, doc.lines))).from
  }

  // MARK: Cursor and symbols

  /** `position(ofCharacter:)`: 1-based line and column. */
  private position(pos: number): { line: number; column: number } {
    const line = this.view.state.doc.lineAt(pos)
    return { line: line.number, column: pos - line.from + 1 }
  }

  private updateCursor(): void {
    const { line, column } = this.position(this.view.state.selection.main.head)
    if (this.document.cursorLine === line && this.document.cursorColumn === column) return
    this.document.update((d) => {
      d.cursorLine = line
      d.cursorColumn = column
    })
  }

  /// `scheduleSymbolLookup()`: the identifier at the caret, looked up
  /// (debounced) for the status bar: the server's hover when there is one,
  /// else the index.
  private scheduleSymbolLookup(): void {
    const state = this.view.state
    const caret = state.selection.main.head
    const range = this.identifierAround(caret)
    const word = range ? state.sliceDoc(range.from, range.to) : null
    if (word === this.lastSymbolWord) return
    this.lastSymbolWord = word
    if (this.symbolTimer !== null) clearTimeout(this.symbolTimer)
    this.symbolTimer = null
    this.symbolGeneration += 1
    if (word === null || word.length < 2) {
      if (this.document.cursorSymbol !== null || this.document.cursorHover !== null) {
        this.document.update((d) => {
          d.cursorSymbol = null
          d.cursorHover = null
        })
      }
      return
    }
    const { line, column } = this.position(caret)
    const generation = this.symbolGeneration
    const document = this.document
    const project = this.project
    const current = () => generation === this.symbolGeneration && this.lastSymbolWord === word
    this.symbolTimer = setTimeout(() => {
      this.symbolTimer = null
      void (async () => {
        if (document.lspServer !== null) {
          const hover = await languageServerHover(document, line - 1, column - 1, project)
          if (!current()) return
          document.update((d) => (d.cursorHover = hover !== null ? firstHoverLine(hover) : null))
        } else if (document.cursorHover !== null) {
          document.update((d) => (d.cursorHover = null))
        }
        const symbols = await findSymbols(word, 'exact', 5, project, document.path)
        if (!current()) return
        document.update((d) => (d.cursorSymbol = symbols[0] ?? null))
      })()
    }, SYMBOL_LOOKUP_DELAY_MS)
  }

  private jumpToDefinition(pos: number): void {
    const range = this.identifierAround(pos)
    if (!range) return
    const word = this.view.state.sliceDoc(range.from, range.to)
    const { line, column } = this.position(pos)
    jumpToDefinition(word, line - 1, column - 1, this.document, this.project)
  }

  // MARK: Completion

  private completionHost(): CompletionHost {
    return {
      view: () => (this.destroyed ? null : this.view),
      hasServer: () => this.document.lspServer !== null,
      triggers: () => this.document.lspTriggers,
      isWordCharacter: (character) => character.length === 1 && this.isWord(character.charCodeAt(0)),
      lastTyped: (state) => state.field(lastTypedField, false) ?? null,
      wordStart: (state, pos) => this.identifierStart(state, pos),
      localCandidates: (prefix, hasServer) => this.localCandidates(prefix, hasServer),
      remote: (prefix, pos, hasServer) => this.remoteCandidates(prefix, pos, hasServer),
      insert: (view, item, from, to, completion) => this.insertCompletion(view, item, from, to, completion),
    }
  }

  /** The `remote` closure of `offerCompletion()`. */
  private async remoteCandidates(prefix: string, pos: number, hasServer: boolean): Promise<CompletionItem[]> {
    if (this.destroyed) return []
    if (hasServer) {
      const { line, column } = this.position(Math.min(pos, this.view.state.doc.length))
      const items = await languageServerCompletions(this.document, line - 1, column - 1, this.project)
      const lowered = prefix.toLowerCase()
      return items
        .filter((item) => prefix.length === 0 || item.label.toLowerCase().startsWith(lowered) || (item.filter_text?.toLowerCase().startsWith(lowered) ?? false))
        .map(serverCompletionItem)
    }
    if (prefix.length < 2) return []
    const symbols = await findSymbols(prefix, 'prefix', 40, this.project, this.document.path)
    return symbols.map(symbolCompletionItem)
  }

  /// `localCandidates(prefix:hasServer:)`: definitions in the buffer (unsaved
  /// ones included), then keywords (unless the server supplies them) and
  /// words of the buffer.
  private localCandidates(prefix: string, hasServer: boolean): CompletionItem[] {
    const lowered = prefix.toLowerCase()
    this.scanBuffer()
    const items: CompletionItem[] = []
    for (const definition of this.bufferDefinitions) {
      if ((prefix.length === 0 || definition.label.toLowerCase().startsWith(lowered)) && definition.label !== prefix) items.push(definition)
    }
    if (!hasServer) {
      for (const keyword of keywordsFor(this.document.language)) {
        if (keyword.toLowerCase().startsWith(lowered) && keyword !== prefix) items.push(keywordCompletionItem(keyword))
      }
    }
    if (prefix.length === 0) return items
    for (const word of this.bufferWords) {
      if (word.toLowerCase().startsWith(lowered) && word !== prefix) items.push(wordCompletionItem(word))
    }
    return items
  }

  /// `scanBuffer()`: rebuilds `bufferWords` (identifiers of three or more
  /// characters) and `bufferDefinitions` (`fn name`, `class Name`, `let
  /// name`, …), at most once a second.
  private scanBuffer(): void {
    const now = Date.now()
    if (!this.bufferScanDirty || now - this.bufferScanStamp <= 1000) return
    const text = this.document.text
    const hyphens = this.hyphenatedWords
    const words = new Set<string>()
    let start = -1
    let hasNonHyphen = false
    const flush = (end: number) => {
      if (start >= 0 && end - start >= 3 && hasNonHyphen) words.add(text.slice(start, end))
      start = -1
      hasNonHyphen = false
    }
    for (let i = 0; i < text.length; i += 1) {
      const code = text.charCodeAt(i)
      const letter = (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a) || code === 0x5f
      const digit = code >= 0x30 && code <= 0x39 && start >= 0
      const hyphen = hyphens && code === 0x2d
      if (letter || digit || hyphen) {
        if (start < 0) start = i
        if (!hyphen) hasNonHyphen = true
      } else {
        flush(i)
      }
    }
    flush(text.length)
    this.bufferWords = words
    this.bufferDefinitions = bufferDefinitions(text, this.document.path)
    this.bufferScanStamp = now
    this.bufferScanDirty = false
  }

  /** `insert(_:replacing:)`: the item's text over the word (or the server's replace range). */
  private insertCompletion(view: EditorView, item: CompletionItem, from: number, to: number, completion: Completion): void {
    const state = view.state
    let target = { from, to }
    const edit = item.replaceRange
    if (edit && edit.start_line === edit.end_line) {
      const length = state.doc.length
      const start = Math.min(length, this.lineStart(edit.start_line + 1) + edit.start_character)
      const end = Math.min(length, this.lineStart(edit.end_line + 1) + edit.end_character)
      if (end >= start && start <= from && end >= from) target = { from: start, to: Math.max(end, to) }
    }
    const insert = item.insertText.replace(/\r\n|\r|\n/g, state.lineBreak)
    view.dispatch({
      changes: { from: target.from, to: target.to, insert },
      selection: { anchor: target.from + state.toText(insert).length },
      annotations: pickedCompletion.of(completion),
      userEvent: 'input.complete',
      scrollIntoView: true,
    })
  }

  /// Hands the popup its rows: CodeMirror's open completion (its order is the
  /// session's), kept while a refresh is pending so the popup does not blink.
  private publishCompletion(state: EditorState): void {
    const status = completionStatus(state)
    if (status === null) {
      this.session.closed()
      this.setPanel(null)
      return
    }
    if (status === 'pending') return
    const options = currentCompletions(state)
    if (options.length === 0) {
      this.setPanel(null)
      return
    }
    const selectedIndex = selectedCompletionIndex(state) ?? 0
    const previous = this.panel
    if (previous && previous.options === options && previous.selectedIndex === selectedIndex) return
    const items =
      previous && previous.options === options
        ? previous.items
        : options.map((option) => this.session.itemOf(option)).filter((item): item is CompletionItem => item !== null)
    this.setPanel({ view: this.view, options, items, selectedIndex, prefix: this.session.prefix, from: this.session.from })
  }

  private setPanel(snapshot: PanelSnapshot | null): void {
    if (snapshot === null && this.panel === null) return
    this.panel = snapshot
    this.output.panel(snapshot)
  }

  // MARK: Text helpers

  /** CSS and HTML names (`btn-primary`, `--brand`, `aria-label`) keep their hyphens. */
  private get hyphenatedWords(): boolean {
    return this.document.language === 'css' || this.document.language === 'html'
  }

  private isWord(code: number): boolean {
    return isIdentifier(code) || (this.hyphenatedWords && code === 0x2d)
  }

  /** `identifierRange(endingAt:)`'s start: the identifier whose last character sits right before `pos`. */
  private identifierStart(state: EditorState, pos: number): number {
    const line = state.doc.lineAt(pos)
    let start = pos - line.from
    while (start > 0 && this.isWord(line.text.charCodeAt(start - 1))) start -= 1
    return line.from + start
  }

  /** `identifierRange(around:)`: the identifier containing or touching `pos` (not one starting with a digit). */
  private identifierAround(pos: number): { from: number; to: number } | null {
    const line = this.view.state.doc.lineAt(pos)
    const text = line.text
    let start = pos - line.from
    let end = start
    while (start > 0 && this.isWord(text.charCodeAt(start - 1))) start -= 1
    while (end < text.length && this.isWord(text.charCodeAt(end))) end += 1
    if (end <= start) return null
    const first = text.charCodeAt(start)
    if (!isIdentifierStart(first) && !(this.hyphenatedWords && first === 0x2d)) return null
    return { from: line.from + start, to: line.from + end }
  }
}

// MARK: - Helpers

function isIdentifierStart(code: number): boolean {
  return (code >= 0x41 && code <= 0x5a) || (code >= 0x61 && code <= 0x7a) || code === 0x5f
}

function isIdentifier(code: number): boolean {
  return isIdentifierStart(code) || (code >= 0x30 && code <= 0x39)
}

/** A remembered selection as far as the text still has it; null when it cannot be read. */
function restoredSelection(json: unknown, length: number): EditorSelection | null {
  try {
    const { main } = EditorSelection.fromJSON(json)
    return EditorSelection.single(Math.min(main.anchor, length), Math.min(main.head, length))
  } catch {
    return null
  }
}

/** `firstHoverLine(_:)`: the signature line of a hover, the first non-empty line that is not a fence. */
function firstHoverLine(contents: string): string | null {
  for (const raw of contents.split('\n')) {
    const line = raw.trim()
    if (line.length > 0 && !line.startsWith('```') && !line.startsWith('---')) return line
  }
  return null
}

/** `definitions(in:path:)`: definitions by their introducing keyword, with the line they sit on as the signature. */
function bufferDefinitions(text: string, path: string): CompletionItem[] {
  const items: CompletionItem[] = []
  const seen = new Set<string>()
  const lineStarts = [0]
  for (let i = 0; i < text.length; i += 1) if (text.charCodeAt(i) === 0x0a) lineStarts.push(i + 1)
  DEFINITION_PATTERN.lastIndex = 0
  for (const match of text.matchAll(DEFINITION_PATTERN)) {
    const keyword = match[1]
    const name = match[2]
    if (keyword === undefined || name === undefined || seen.has(name)) continue
    seen.add(name)
    const index = match.index
    const lineFrom = text.lastIndexOf('\n', index - 1) + 1
    let lineTo = text.indexOf('\n', index + match[0].length)
    if (lineTo < 0) lineTo = text.length
    const signature = text.slice(lineFrom, lineTo).trim().slice(0, 80)
    let low = 0
    let high = lineStarts.length - 1
    while (low < high) {
      const mid = (low + high + 1) >> 1
      if ((lineStarts[mid] ?? 0) <= index) low = mid
      else high = mid - 1
    }
    items.push(bufferDefinitionItem(name, definitionKind(keyword), signature, path, low + 1))
  }
  return items
}

function definitionKind(keyword: string): string {
  switch (keyword) {
    case 'fn':
    case 'func':
    case 'function':
    case 'def':
    case 'macro_rules!':
      return 'function'
    case 'class':
      return 'class'
    case 'struct':
    case 'extension':
    case 'impl':
      return 'struct'
    case 'enum':
      return 'enum'
    case 'trait':
    case 'interface':
    case 'protocol':
      return 'interface'
    case 'type':
    case 'typealias':
      return 'type_alias'
    case 'mod':
    case 'module':
    case 'namespace':
      return 'module'
    default:
      return 'variable'
  }
}

function pathExtension(path: string): string {
  const slash = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'))
  const name = slash < 0 ? path : path.slice(slash + 1)
  const dot = name.lastIndexOf('.')
  return dot > 0 ? name.slice(dot + 1).toLowerCase() : ''
}
