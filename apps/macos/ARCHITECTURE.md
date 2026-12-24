# Context for macOS — architecture and build contract

A native SwiftUI desktop app for the Context coding agent. It reuses the
Rust runtime through one new CLI subcommand, `ctx serve`
([docs/desktop-protocol.md](../../docs/desktop-protocol.md), implemented in
`crates/cli/src/serve.rs`): the app launches it as a child process and
renders the same events the TUI consumes. All data (sessions, tasks, index,
memories) stays in `~/.context-agent`, so the TUI, `ctx run` and the app
share history.

## Toolchain and rules

- Xcode 26 / Swift 6.3 toolchain, **Swift language mode 5** (`SWIFT_VERSION = 5.0`,
  `SWIFT_STRICT_CONCURRENCY = minimal`), deployment target **macOS 26.0**.
- SwiftUI first; AppKit where SwiftUI lacks the control (`NSOpenPanel`,
  `NSSavePanel`, `NSPasteboard`, `NSWorkspace`, `NSTextView` for the composer).
- Third-party packages only where the platform has no equivalent (SwiftTerm,
  the tree-sitter stack, Sparkle). No network code in Swift: the backend does
  it. The one exception is Sparkle's updater ("Updates" under Build and run).
- `@Observable` (Observation framework) for state; all state objects are
  `@MainActor`. Backend I/O runs off the main actor and hops back with
  `Task { @MainActor in }` — never `DispatchQueue.main.sync`.
- No force unwraps outside tests; no `fatalError` in shipping paths; errors
  surface per the routing table below.
- Views are small: one primary `struct` per file plus private subviews.
  Styling goes through `Theme` and the modifiers in `Theme/Modifiers.swift`.
- Strings are plain English; no localization tables.
- Look at the screenshots in `docs/images/` before writing any view:
  `new-chat.png` (home / empty chat) and `hero.png` (tool timeline).

### @Observable rules (Swift 5 mode)

1. Never replace an instance stored in a dictionary of observables
   (`ProjectState.chats[id]`): `ProjectState.chat(for:)` is the only way to
   obtain a `ChatState`, and it always returns the same instance.
2. Every scene (`WindowGroup`, `Settings`) and every `#Preview` injects
   `.environment(appState)`; views read it with `@Environment(AppState.self)`.
3. Bindings into class properties use `@Bindable var chat = chat` inside
   `body` (`$chat.draft`).
4. `Preferences` is an `@MainActor @Observable final class` with plain
   `var`s and `didSet { UserDefaults.standard.set(...) }`; property wrappers
   (`@AppStorage`) are not allowed in observable classes. Caches are
   `@ObservationIgnored`.
5. Reads inside `.task {}` / closures register no dependencies; only reads
   during `body` do.
6. `ProjectState: Identifiable` (`id`), `ChatState: Identifiable`
   (`sessionId`) so `ForEach` over them works.
7. `@MainActor` classes are constructed only from the App struct or other
   main-actor code.
8. Mutate `chat.transcript` in place (`chat.transcript.update(assistantAt:)`,
   `chat.transcript.append(...)`); never copy the struct out, mutate and
   assign back (that copies the whole array).

### Scrolling performance rules

AppKit apps scroll tables of reused cells and text views that draw in one
pass; a SwiftUI stack of thousands of small views does not. Inside anything
that scrolls:

1. Monospace blocks (tool output, code fences, approval details) are one
   `LineList` = one `Text`, never one `Text` per line. Long diffs and files
   go to an `NSTextView` (`DiffPage`, `CodeEditor`, the full-output sheet).
2. No nested `ScrollView` unless the block really exceeds its cap
   (`ToolOutputView.inlineLineLimit`); a nested scroll view steals the
   wheel from the transcript and adds an `NSScrollView` per card.
3. No per-row `.help()` that repeats what the row shows: tooltips are
   tracking rects AppKit re-registers on every scroll tick.
4. One hover handler per row; rows that are rebuilt by a parent on every
   event (`ToolRow`, `FileRow`) are `Equatable` and applied with
   `.equatable()`.
5. Anything parsed or highlighted from text goes through a `RenderCache`
   (`MarkdownView`, `MarkdownInline`, `LineList`), so a row scrolling back
   into view costs a dictionary lookup.
6. Judge smoothness on a Release build (`-configuration Release`): with
   `-Onone` SwiftUI's layout and attribute graph run several times slower
   than any shipping app the user compares against.
7. Long lists are windowed. With every row in a `VStack`, each streamed
   update re-rendered every row: at 30 runs (~180 items) a 9 s sub-agent
   run kept the main thread busy for over three minutes. The transcript
   and the Inspector's agent view load only a `TailWindow` of their items
   (Components/TailWindow.swift): the newest page, opened at the bottom,
   a page more as the user scrolls up, the far end unloaded past the
   limit and loaded again on the way back. Unloaded items stand as empty
   space at the measured average row height (`TailWindowSpacer`), so the
   scroller stands for the whole list and keeps its size as pages load;
   the scroller dragged into that space loads the items that belong there.
   The windowed rows are a plain `VStack` (exact heights; a `LazyVStack`
   anchors on estimated heights and the view jumps when items load), and
   `ScrollKeeper` holds the distance from the bottom while rows load or
   unload above the visible ones — SwiftUI's
   `defaultScrollAnchor(_:for: .sizeChanges)` is not applied during a live
   scroll. Rows measuring in at other than the average height still
   resize the knob, so `ScrollKeeper` swaps in a `SmoothScroller`
   (Components/SmoothScroller.swift) whose knob glides to its new size
   and place over a third of a second when the document's height changes;
   scrolling and knob drags are not smoothed. Loads and unloads have a gap between their thresholds, or a
   short page loads and unloads in a loop and the scroller pulses. Following the bottom stops as soon as the user
   scrolls (wheel, scroller drag, trackpad: `FollowState`) or jumps to a
   find match, and resumes only at the bottom of a window that reaches the
   newest item, reached by scrolling down or by a gesture that ends there
   — never on the way up (a gesture starting at the bottom spends its
   first frames within reach of it).
8. Rows read only what they draw, and only state that changes when they
   change: a committed row must not depend on anything a running task
   mutates per event (`ChatState.liveAgents`, `live`, `status`). Derive a
   stored, rarely-changing value instead (`ChatState.followedAgentId`).
   Environment values carrying closures are `Equatable` on their data
   (`FileReferenceContext`), or every rebuild of the parent redraws every
   message.
9. Measure before and after: `CTX_PERFBENCH=1` with `--autotest` runs
   `PerfBench` (see "Self-test mode") and writes `perf.json`.

## Directory layout and file ownership

```
crates/cli/src/serve.rs                       # R1  `ctx serve` JSON-RPC server (docs/desktop-protocol.md)
crates/cli/src/main.rs                        # R1  +`mod serve;`, `Command::Serve { mock }`, one match arm (surgical edits only)
crates/cli/Cargo.toml                         # R1  +`toml = { workspace = true }` appended to [dependencies]

apps/macos/
  ContextAgent.xcodeproj/project.pbxproj      # (written, verified)  objectVersion 77, one synced root group, Embed ctx backend phase
  scripts/embed-ctx.sh                        # (written)  cargo build + copy + codesign into Contents/Helpers/ctx
  ContextAgent/                               # synced folder == the app target (every file under it is compiled/bundled)
    App/
      ContextAgentApp.swift                   # S4  @main: signal(SIGPIPE, SIG_IGN); WindowGroup(MainWindow) .windowStyle(.hiddenTitleBar) .defaultSize(1180, 780); AppCommands (no Settings scene: ⌘, opens the profile page)
      AppCommands.swift                       # V1  menu commands / keyboard shortcuts (Commands) — the ONLY owner of ⌘⏎, ⌘⌫, Esc handling, Open Recent
      AppState.swift                          # S3  root @Observable state + all user intents + notification routing
      ProjectState.swift                      # S3  per-project state (sessions, chats, index, git, models, doctor)
      ChatState.swift                         # S3  per-session live state + TranscriptReducer + queue + log lines
      Toasts.swift                            # S3  Toast model + ToastCenter (dedupe 10 s, 5 s auto-dismiss, optional Details action)
      Notifications.swift                     # S3  TaskNotifier: UNUserNotificationCenter wrapper + dock badge
      LaunchOptions.swift                     # S4  parses --mock, --autotest DIR, --project PATH, CTX_DESKTOP_MOCK; exposes LaunchOptions.current
      UITestDriver.swift                      # S4  scripted self-test run + window screenshots (see "Self-test mode")
      GatewayState.swift                      # S3  ModelGateway account: GatewayState (@Observable) + AppState intents (device sign-in, sign-out, refresh, endpoint switch)
      Updater.swift                           #     Sparkle self-updates: Updater (@Observable, AppState.updater), Developer ID gate, relaunch waits for running tasks
    Backend/
      Protocol.swift                          # (written) DTOs, AgentEvent decoding, JSONValue, TaskRunOptions, BackendError
      JSONRPC.swift                           # S1  RPCConnection actor: framing, ids, pending continuations, notification dispatch
      BackendProcess.swift                    # S1  Process + pipes + strict-LF line reader + stderr ring buffer
      BackendClient.swift                     # S1  typed async API (see below) + State + stderrLog
      BackendLocator.swift                    # S1  find the ctx binary; returns (found, searched)
      BackendLaunch.swift                     #     how a child starts: `.local(binary)` or `.ssh(host)` → executable + arguments (`ssh -o BatchMode=yes … -- host 'env PATH=… ctx serve'`), POSIX quoting
      Environment.swift                       # S1  KeychainStore, LoginShellEnvironment (one zsh run, cached), BackendEnvironment.build
    Models/
      Transcript.swift                        # (written) TranscriptItem and friends, Transcript, TranscriptFormat
      RecentProject.swift                     # S3  persisted recents (Application Support JSON) + pinned; a recent carries `hostId`/`hostName` for a folder on a remote host, keyed by `RecentProject.key` (`ctx-ssh://<host>/path`)
      SSHHost.swift                           #     SSHHost (name, address, user, port, identity file, remote ctx path, extra ssh options), SSHHostStore (ssh-hosts.json), RemoteProjectRef (the `ctx-ssh://` key), SSHConfigHosts (~/.ssh/config Host aliases)
      Preferences.swift                       # S3  UserDefaults-backed settings (@Observable)
      ModelCatalog.swift                      # S3  models list cache, recents per base URL, fuzzy ranking, prefix grouping
      ToolMetadata.swift                      # S2  tool name → icon, label, category chip, verbs, path argument
      ComposerAttachment.swift                # V4  composer attachments, prompt references, hover-card preview loading
      AttachmentUpload.swift                  #     attachment → task/run images/files, pasted files, Application Support store
    Theme/
      AppFont.swift                           # S2  bundled typefaces (Inter, Geist Mono) and their Font/NSFont helpers
      Theme.swift                             # S2  color/typography/metric tokens (light + dark), Color.adaptive
      Modifiers.swift                         # S2  card, hoverHighlight, kbd, hairline, floatingShadow, selectableText
      Icons.swift                             # S2  every SF Symbol name used in the app + LogoView (✳)
    Components/
      BrailleSpinner.swift                    # S2  ⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏ @ 80 ms; reduced-motion static ⠿; InlineDots
      ProgressRing.swift                      #     circular progress (opening / indexing a project); turning quarter arc until the total is known
      Chip.swift                              # S2  rounded label chips (neutral / tinted / badge)
      IconButton.swift                        # S2  icon buttons with hover, tooltip and accessibility label
      SearchField.swift                       # S2  rounded search field with kbd hint
      TextFind.swift                          #     ⌘F in text: which NSTextViews have a find bar, showing it, the selection Find in Files starts from
      CopyButton.swift                        # S2  copy-to-pasteboard with "Copied" feedback
      StatusPill.swift                        # S2  completed/blocked/failed/cancelled/running pills (text + colour)
      DisclosureRow.swift                     # S2  chevron row used by timeline + thinking + notices
      EmptyPlaceholder.swift                  # S2  centered icon + title + subtitle (+ optional action)
      HalftoneHeader.swift                    # S2  dotted gradient decoration (accessibilityHidden)
      LineList.swift                          # S2  monospace lines as one cached Text (optional highlighter); caps rendering
    Markdown/
      MarkdownParser.swift                    # S2  block parser: headings, paragraphs, lists, quotes, fences, tables, hr
      MarkdownView.swift                      # S2  renders [MarkdownBlock]; inline via AttributedString(markdown:); links via openURL
      CodeBlockView.swift                     # S2  language label, copy button, horizontal scroll, highlighter
      SyntaxHighlighter.swift                 # S2  regex tokens: strings, comments, keywords, numbers, json keys
    Views/
      MainWindow.swift                        # V1  HStack: SidebarView | DetailView | InspectorView; toasts overlay; openURL handler
      Sidebar/SidebarView.swift               # V1  nav items, Projects section, Recents, account button
      Sidebar/SidebarRows.swift               # V1  NavRow, ProjectRow, WorktreeRow (nested under its parent; merge / remove confirms), SessionRow (hover, badges, context menus, inline rename, delete confirm)
      Sidebar/SidebarProjects.swift           #     SidebarProjectEntry, the project rows of one host in their dragged order
      Sidebar/SidebarReorder.swift            #     SidebarOrder, ReorderDrag, ReorderableRows, reorderSource(): dragging rows
      Sidebar/HostRows.swift                  #     the "Remote" section: HostRow per configured SSH host (status dot / spinner, click → folder picker, Connect / Reconnect / Disconnect / Remove) with its projects, opening rows and pinned remote recents nested under it
      Remote/RemoteFolderPicker.swift         #     the remote folder picker sheet (`AppState.remotePicker`): host picker, path field, parent / home, `fs/list` directory rows with a git glyph, Open
      Remote/RemoteHostsSettingsSection.swift #     Settings → Remote hosts: host rows with state and hint, Add host… (with ~/.ssh/config aliases), the editor sheet with Test connection
      Welcome/WelcomeView.swift               # V1  hero, Open a project…, recents grid, Connect-a-model card, backend failure panel, onDrop
      Palette/CommandPalette.swift            # V1  ⌘K: chats (title + task objectives) + actions, keyboard navigation
      Detail/DetailView.swift                 # V1  TopBar (tabs, search, approvals pill, project chip, approval chip, inspector toggle, settings) + tab content
      Inspector/InspectorView.swift           # V1  right pane: header with the icon tab switcher, the selected tab under it
      Inspector/RunTab.swift                  # V1  Run tab: its sections in order, and "This run" / "Last run"
      Inspector/ModelSection.swift            # the project's model: logo, name, maker, limits, price, capabilities, errors, savings (`ModelFacts`)
      Inspector/ContextSection.swift          # the last prompt's parts over the model's window (`ContextLayout`), Compact in "…"
      Inspector/ChangesSection.swift          # uncommitted files + Commit…; push, pull, merge in "…"
      Inspector/BackendSection.swift          # shown only while the backend is unhealthy + the Backend details sheet (`BackendSheet`)
      Inspector/InspectorSection.swift        # building blocks: section, heading, "label … value" row, "…" menu, note
      Inspector/FilesTab.swift                # V3  Files tab: lazily expanded project tree with git status letters; click opens the Editor tab; New File · New Folder · Rename · Duplicate · Move to Trash (file/create · file/move · file/copy · file/delete), names typed in the tree
      Editor/EditorModeView.swift             # Editor mode: icon rail, left pane, open files over the terminal, chat, status bar
      Editor/EditorView.swift                 # V3  the open files: tabs, breadcrumb, banners (conflict, truncated), the file
      Editor/SearchPane.swift                 # find in files as a left pane (`FileSearch`, over `files/grep`)
      Editor/CodeEditor.swift                 # V3  NSTextView (TextKit 1), 20 pt lines, the current line's band, tree-sitter colouring (SyntaxHighlighter for languages without a grammar), auto-indent, ⌘-click to definition, the menu of a change mark
      Editor/EditorGutter.swift               # V3  ruler beside the text: line numbers and the marks for lines that differ from the last commit (tooltip, click, accessibility)
      Editor/ChangeTracker.swift              # V3  one file's committed text (git/diff taken back from file/read) and what the buffer changed in it, debounced and off the main thread
      Editor/LineDiff.swift                   # V3  TextLines, LineChange, CommittedText.changes: a bounded Myers line diff
      Editor/TreeSitterHighlighter.swift      # V3  Neon TreeSitterClient + TextSystemStyler; colours as layout-manager temporary foreground attributes so diagnostics' underlines survive
      Editor/TreeSitterGrammars.swift         # V3  grammar registry (14 grammars, Swift packages pinned by revision in the pbxproj); joins JS/TS query files; resolves injected languages
      Editor/CompletionPanel.swift            # V3  completion popup: language-server items, else index symbols + buffer definitions + keywords + buffer words, in a child NSPanel
      Editor/MediaViews.swift                 # V3  image (fit / 100% over a checkerboard), PDF (PDFKit) and binary-file views of the Editor tab
      Inspector/TerminalTab.swift             # V1  Terminal tab: shell tab strip + embedded SwiftTerm view
      Inspector/AgentsTab.swift               # V3  Agents tab: one tab per sub-agent of the chat + the selected agent's view
      Inspector/BrowserTab.swift              # Browser tab: toolbar (back/forward/reload, address, open externally) + the project's WKWebView; agent status line
      App/BrowserWorkspace.swift              # per-project WKWebView the user browses and the agent drives (`browser/request` → actions → `browser/respond`)
      Chat/ChatView.swift                     # V2  transcript (windowed rows + live turn), day separators, auto-follow, find bar, action row, composer dock
      Chat/TranscriptEntries.swift            # TranscriptLayout: items → rows (work between two messages is one activity line), RunContext of an outcome
      Chat/ActivityView.swift                 # the activity line, its spinner and what opens under it; ActivityMemory (what is open)
      Chat/ActivitySummary.swift              # "Thought for 4s, read 5 files"; test totals read from command output (CommandResult)
      Chat/UserMessageView.swift              # your message: card, attached-file chips, images, folding, in-place editor
      Chat/ChatCard.swift                     # the white card, the chat's measures (ChatMetrics), files listed in a message (MessageAttachments)
      Chat/ChangesCardView.swift              # "3 files changed +64 −5" with Undo and Review, a row per file
      Chat/ChatPreviewData.swift              # sample chats for previews and the self-test's 04b-chat-states
      Chat/EmptyChatView.swift                # V2  "Where should we begin?" + composer + generated starter cards (`suggest/starters`) + connect-a-model card
      Chat/TranscriptItemViews.swift          # V2  AssistantMessageView (hover toolbar), the report popover, NoticeView
      Chat/ThinkingView.swift                 # V2  the reasoning behind an activity line
      Chat/ToolTimelineView.swift             # V3  tool rows with expandable cards, Stopped/Failed
      Chat/AgentTimelineView.swift            # V3  sub-agents (Ultra effort): header, one row per agent; a row opens the agent in the Inspector Agents tab
      Chat/ToolOutputView.swift               # V3  Arguments | Output segments, format label, copy, caps, "Open full output" sheet
      Chat/ApprovalCardView.swift             # V3  pending approval with Deny / Approve for session / Approve; resolved state
      Chat/OutcomeCardView.swift              # V3  end of a run: status (unless completed), summary, changes card, unresolved, checks, footer
      Chat/RewindSheet.swift                  # RewindRequest (edit a sent message / undo a turn) + the keep-or-revert sheet
      Composer/ComposerView.swift             # V4  ComposerTextView (NSTextView), +, model chip (model + effort), send/stop, queue row
      Composer/ComposerStrip.swift            # V4  under the card: project and branch menus, indexing while running or failed, permissions menu
      Composer/WorkspaceMenus.swift           # V4  ProjectMenu, BranchMenu (also the Changes page's branch button), moveDraft
      Composer/AttachmentViews.swift          # V4  attachment chips, hover preview card, drop highlight
      Composer/HoverCardPanel.swift           # V4  the floating panel of the attachment preview
      Composer/ModelPicker.swift              # V4  searchable list, recents, groups, keyboard nav, custom name, states
      Composer/ModelPickerPanel.swift         # V4  the window it opens in, above or below the composer's card
      Composer/EffortSlider.swift             # V4  the picker's effort section: Auto switch, slider, saving
      Composer/ModelLogo.swift                # V4  a model's lab logo
      Changes/ChangesView.swift               # V5  file list with checkboxes, commit box, branch bar, card headers, menus
      Changes/GitSheets.swift                 # PushSheet, NewBranchSheet, CommitFileSheet
      App/GitActions.swift                    # AppState extension: include/leave out, discard, commit (box, file, amend, undo), push/pull/refresh, branches, log, commit message generation
      App/WorktreeActions.swift               # AppState extension: parallel sessions through `worktree/*` (new worktree chat, send the draft in a new worktree, open / remove / merge a worktree)
      App/RemoteHosts.swift                   # RemoteConnection (one `ssh <host> ctx serve` per host) + AppState extension: connect / disconnect / reconnect, open a project on a host, remembered remote projects at launch, host CRUD, Test connection (see "Remote hosts (SSH)")
      Changes/DiffPage.swift                  # V5  all diffs as cards on one page (NSTextView)
      Changes/ParsedDiff.swift                # V5  unified diff parser
      Models/ChangeCard.swift                 # one card (path, half, parsed diff) and how the cards load
      Components/AppButton.swift              # outline / primary / destructive buttons, CheckBox, LineCounts
      Components/ResizeHandle.swift           # drag strip on a pane's edge; double-click restores the default size
      Project/ProjectView.swift               # V5  index/git/validation/languages/doctor/memories/tasks cards
      Settings/SettingsView.swift             # V5  ProfileView (the account button's page) tabs: Account, General, Model, BYOK, Spending, Billing, Permissions, Appearance
      Settings/SettingsSections.swift         # V5  the individual forms
      Composer/MentionMenu.swift              # V6  `@` mentions: MentionBridge (NSTextView ↔ SwiftUI: @word under the cursor, keys, insert, tint) + the menu above the composer (Apps from mcp/status, Files from files/search)
      Apps/AppsView.swift                     # V6  Apps: marketplace (search, prompt banner, two-column catalog) + per-app page (status, Connect/Disconnect, tool permission toggles, Computer Use permissions) + connect page (logos, credentials, "What Context can access" checkboxes → exclude_tools, Cancel/Approve)
    Resources/Assets.xcassets/Logos/          # brand marks for catalog apps (logo-github, logo-mcp, logo-upstash, logo-playwright; SVG, template where single-colour)
    Resources/Assets.xcassets/Banners/        # banner-marketplace (warm) and banner-app (teal): the photographic backgrounds of the Apps prompt banners
    Resources/Assets.xcassets/                # (written) AccentColor, empty AppIcon
```

R1 is the Rust agent; S1–S4 are phase-1 Swift agents (foundation); V1–V5
phase-2 agents (views). An agent touches only its files. Shared needs go
through the contracts below; a view agent that needs a helper that does not
exist adds a `private` one in its own file.

**Phase-1 compile gate.** S4 writes `ContextAgentApp.swift` plus compiling
placeholder files `Views/MainWindow.swift`, `App/AppCommands.swift`,
`Views/Settings/SettingsView.swift` (a `Text("…")` body each) so the Xcode
project builds at the end of phase 1; V1/V5 later **replace those three
files wholesale** (the one allowed exception to ownership).

## Design system (from the screenshots)

Light, airy, editorial. White surfaces on an off-white canvas, 1 px hairline
borders, 12–16 px radii, generous whitespace, Inter text and Geist Mono code, muted gray
secondary text, a single blue accent used sparingly (send button, selection,
links). Dark mode mirrors it with graphite surfaces.

Tokens (`Theme.swift`, `static let`, each a `Color` built from light/dark
pairs via `Color.adaptive(light:dark:)`):

| token | light | dark | use |
|---|---|---|---|
| `canvas` | `#FFFFFF` | `#1C1C1E` | window / content background (= `surface`) |
| `surface` | `#FFFFFF` | `#1C1C1E` | cards, composer, popovers |
| `surfaceRaised` | `#F4F4F5` | `#2B2B2F` | hover, selected rows, chips |
| `sidebar` | `#FFFFFF` | `#1C1C1E` | sidebar background (= `surface`); panes and cards are separated by hairlines and shadows, not tints |
| `border` | `#EDEDEF` | `#2F2F34` | hairlines |
| `borderStrong` | `#DFDFE2` | `#404046` | focused inputs |
| `textPrimary` | `#262629` | `#EDEDEF` | |
| `textSecondary` | `#5E6066` | `#A8AAB0` | |
| `textTertiary` | `#85878D` | `#7C7E85` | placeholders, timestamps |
| `accent` | `#2F7BF6` | `#5B9BFF` | send, links, selection ring |
| `accentSoft` | `#DCEBFD` | `#1E3A5F` | send button background |
| `success` | `#1A9E57` | `#3DD68C` | |
| `warning` | `#B86E00` | `#F5B544` | |
| `danger` | `#D93A3A` | `#FF6B6B` | |
| `codeBackground` | `#F6F6F7` | `#1E1E21` | code blocks, tool output |
| `codeString` | `#1B8A3D` | `#7EE2A8` | strings (green like the screenshot) |
| `codeKeyword` | `#6F42C1` | `#C3A6FF` | |
| `codeNumber` | `#B45309` | `#F0B35E` | |
| `codeComment` | `#8A8F98` | `#7A7F88` | |
| `badgeBackground` / `badgeText` | `#FDE7EC` / `#E0245E` | `#4A1F2B` / `#FF7A9A` | attention badges |

Typefaces (`Theme/AppFont.swift`): Inter for the interface and Geist Mono for
code, bundled in `Resources/Fonts` with their licences and registered at
launch. Text uses `Theme.Font`, `.app(size:weight:)` or `.code(size:weight:)`;
`.system(size:)` only sizes icons. The terminal keeps SF Mono, whose block
characters Geist Mono lacks, and the menu bar keeps SF Pro.

Icons: Lucide, never SF Symbols. `Icons` (`Theme/Icons.swift`) names them and
`Image(icon:)` shows them. `node scripts/icons/icons.mjs` (needs
`apps/desktop/node_modules`) draws the names listed in it as custom symbols
into `Resources/Assets.xcassets/Icons`; add a name there for a new icon.

Menus and questions are drawn, never native: `MenuButton { MenuEntry(…) }`,
`MenuPicker` and `.rightClickMenu { … }` (`Components/Menu.swift`: one
non-activating panel, arrow keys, Return, Esc, typing a letter), and
`.confirm(…)` (`Components/ConfirmDialog.swift`; the last button is the main
one and takes Return unless it destroys something). Native on purpose: the
menu bar, open and save panels, and the app-level `NSAlert`s at quit.

Typography (`Theme.Font`): `title` 22 semibold, `heading` 15 semibold,
`body` 14 regular, `secondary` 13, `caption` 12, `mono` 12.5 monospaced,
`sidebar` 13 (medium for the row on show). Metrics (`Theme.Metrics`): `sidebarWidth` 248,
`inspectorWidth` 320, `contentMaxWidth` 760, `radiusSmall` 8, `radius` 12,
`radiusLarge` 16, spacing 4/8/12/16/24/32. `floatingShadow()` = soft
`.black.opacity(0.06)` radius 10 y 4 for composer and popovers.

Logo: the ✳ asterisk glyph (`Icons.LogoView`), 22 pt, `textPrimary`.

Loading: every async wait shows `BrailleSpinner` (never a system
`ProgressView`): sidebar rows while running, model picker,
approval/cancel in flight, settings probe, doctor. With
`accessibilityReduceMotion` the spinner is a static ⠿ labelled "Working".
A project opening and building its index shows `ProgressRing` instead
(recent cards, the composer's strip): an accent arc filled to
`index/progress` done/total, a turning quarter arc until the total is
known (still with Reduce Motion).

Accessibility: every `IconButton` has a non-empty label (tooltip +
`accessibilityLabel`); status pills and failed tool rows carry the status
word in text, not only colour; decorative views are `accessibilityHidden`.

All transcript text, code and tool output is selectable
(`.textSelection(.enabled)` via `.selectableText()`).

### Window layout

`MainWindow` is a `VStack(spacing: 0)`: the window-wide `TopBar` (52 pt),
then, in Editor mode (`appState.isEditorMode`), `EditorModeView`; in Agent
mode an `HStack(spacing: 0)` of `SidebarView` (248 pt, `sidebar` bg,
trailing hairline, hidden with ⌃⌘S, `appState.sidebarVisible`, animated
0.2 s) · `DetailView` · `InspectorView` (320 pt default, leading hairline,
`appState.inspectorVisible`, ⌘⇧I; dragging its leading edge resizes it
260–720 pt, never leaving the centre pane under 420 pt, double-click
restores 320; the width persists as `Preferences.inspectorWidth`). ⌃⌘S and
⌘⇧I act on the mode's own panes (`toggleLeftPane()`, `toggleRightPane()`):
in Editor mode the left pane and the chat. The window uses `.hiddenTitleBar`; the
traffic lights sit over the top bar's 92 pt leading inset, moved by
`TrafficLights.align` to x 18–72 (above the sidebar's icon column) and
centred 25 pt from the top (AppKit
centres them in its 32 pt title strip; the move is re-applied after resize,
full screen and focus changes). `NSWindow.setFrameAutosaveName("Main")`.
Files and folders dropped on the Welcome view (`.onDrop(of: [.fileURL])`)
open as projects (files open their parent directory). Other views do not
accept drops to open projects; composer drops remain attachments.

### Screens

**Account** (`Views/Account/AccountView.swift`, `UsageHeatmap.swift`,
`UsageBarChart.swift`;
state in `App/GatewayState.swift`, wire shapes and usage maths in
`Models/ModelGateway.swift`): the optional "Sign in with ModelGateway"
(`https://www.modelgateway.co`, a `new-api` fork; `docs/desktop-protocol.md`
"ModelGateway"). The sidebar's bottom-left button
reads "Sign in with ModelGateway · Optional" when signed out — clicking it
opens the profile page *and*, when it lands on the Account tab, starts the device flow: `gateway/device/start`,
the browser opens `verification_uri_complete`, the page shows the
`XXXX-XXXX` code (Copy, Open again, Cancel) and `gateway/device/poll` runs
every `interval` s until approved / denied / expired. On approval the
gateway creates a *hidden* device key (not listed under the user's API Keys)
which `ctx serve` stores in its credential store (`credentials.toml`, entry
`modelgateway`); the app never sees it. The account summary is remembered in
`Preferences.gatewayAccount`, and (setting "Route model requests through
ModelGateway", on by default) `config/patch` points `model.base_url` at
`<origin>/v1`, `model.credential` at `modelgateway` and
`model.project_header` at `X-ModelGateway-Project` (setting "Attribute usage
to projects", on by default); idle projects switch provider at once, no
restart. The previous `base_url` is kept in
`Preferences.gatewayPreviousEndpoint`. Signed in, the button shows the avatar initial, the name
and "$X credit", and the page shows, top to bottom: the account
header (name, @username · email, group chip, Balance / Spent / Requests /
This device, Refresh, Open dashboard), **Context credit** (from
`gateway/account`'s `context_credit`: credit only this device key's
requests spend, before any plan or the balance; unclaimed, it offers the
$10 welcome credit with a Claim button that `gateway/context_credit/claim`
enables once the account has a card or crypto top-up, plus Add funds…
switching to the Billing tab; claimed, what is left with a bar; hidden once
spent or when the gateway's reply has no `context_credit`), **Plan** (each active
subscription from `gateway/account`'s `subscriptions`: title, price per
period, days left, a quota bar with the next reset, and the billing
preference; none shows "Pay as you go" with View plans… opening
`<origin>/wallet`; hidden when the gateway's reply has no
`subscriptions`), **Usage** (segmented 24h · 7d · 30d · All in the header,
then Total · By model · By project and Cost · Tokens · Requests; 24h / 7d /
30d draw `UsageBarChart`, one bar per hour (24h) or day (7d, 30d) ending
with the current one, hour or date labels underneath, hover shows the
bucket's figures; All draws `UsageHeatmap`, a GitHub-style
53 × 7 grid of 10 pt squares in four `accent` steps, month labels above,
Mon/Wed/Fri at the left, hover shows the day's figures in the caption; by
model / by project list the series biggest first with a share chip, six at
a time, "Unattributed" for rows without a project), **Settings** (the two
toggles) and **Sign out**
(`gateway/signout` revokes the device key and drops the stored credential;
the previous endpoint is restored). `gateway/usage` fetches 371 days of hourly rows;
`UsageBreakdown.byRange` folds them into local hours / days for each
`UsageRange` off the main actor, so switching the period is instant. The gateway
origin is fixed to `https://www.modelgateway.co`. Everything works without
signing in.

**Sidebar**: rows 32 pt, 13 pt text and 16 pt icons in `textSecondary`
(`textPrimary`, medium for the row on show), 8 pt radius `surfaceRaised` on
hover/selection. Items: *New chat*, *Projects*, *Apps*, and *Welcome* only
while no project is open (otherwise in the account row's "…" and the View
menu); Changes and Project are top-bar tabs only. Section header "Projects" (12 pt, `textTertiary`) then one row per
open project (folder icon, open for the selected project, which gets no grey
fill; name; root and branch in the tooltip; a chevron after the name when
worktrees are nested below, folding them away (`Preferences.collapsedProjects`,
also "Hide/Show Worktrees" in the context menu; a selected worktree stays
visible and hidden ones roll their spinner and unseen count into the project
row); spinner when it is running and not selected; a count chip of its unseen chats; close × on hover; context
menu Pin/Unpin, Reveal in Finder, Close…; the × and Close… confirm first,
naming the running task that closing cancels); pinned recents that are not open
appear muted below (click opens). Past 5 rows (`SidebarFold`) the rest fold
behind "Show N more" / "Show less" (`ShowMoreRow`, which carries the hidden
rows' spinner and unseen count); the selected project always shows. Chats fold
the same way past 12, keeping the selected one and any with a spinner or dot.
Project rows (with their worktrees; pinned and remote ones too, within their
host) and chats can be dragged to another place in their list
(`ReorderableRows`, SidebarReorder.swift; Esc puts the row back, the list
scrolls at its edges). The order is `Preferences.projectOrder` / `chatOrder`:
once chats were dragged they keep their places, new ones come in on top, one
used from below the fold returns to the top, and "Sort chats by most recent" in
a chat's menu forgets the order. Section "Recents": the selected project's
sessions (title truncated; relative time on hover; spinner while running; a
7 pt dot: `warning` (orange) while `chat.needsHelp` — a pending approval or
`ask_user` question, or an unseen blocked finish — shown even while the run
is going, in place of the spinner; otherwise, when `unseen != nil`, `accent`
(blue) finished and not opened yet, `danger` failed or error; context menu Rename (inline `TextField`, Return commits via
`session/rename`, Esc cancels, double-click also starts it) / Delete
(`confirmationDialog` "Delete “<title>”? Its tasks and history are removed."
destructive; disabled with tooltip while that session runs; deleting the
selected chat calls `newChat()`)). At the bottom the account row: avatar, name and
credit (or *Sign in*); click opens the profile page, its "…" menu goes to
one settings tab or the Welcome screen.

**Backend failure panel** (Welcome; the Inspector's backend section shows its summary, `BackendFailure`): title
"ctx not found" / "ctx is too old" / "Backend stopped", the searched paths
or found path, the stderr tail, buttons *Choose binary…* (`NSOpenPanel` →
`preferences.backendPathOverride`), *Copy build command*
(`cargo build --release -p ctx-cli`), *Retry* (`restartBackend()`). Welcome
stays usable (recents visible; "Open a project" disabled with the reason).

**Top bar** (52 pt, full window width above every pane, `canvas`, hairline
below): the **Agent | Editor** switch (`ModeSwitch`, a `surfaceRaised` track
with the current mode's `surface` card; the Editor half needs a project and
shows a `warning` dot while files have unsaved edits); in Agent mode a
divider and the tabs `Chat · Changes 4 · Project` (the one on show has a
`surfaceRaised` fill). Editor is one more project tab
(`SidebarItem.editor`), so it is remembered per project; Agent goes back to
the screen it was left from (`setEditorMode`). The "Search ⌘K" field opens
the palette and is centred in the window by `CenteredBarLayout`, sliding
aside only when a neighbour would overlap. Right: a `warning` pill
"1 approval waiting · “<chat>”" when `appState.pendingApprovals` is non-empty
(click selects that project + chat), the right-pane button (the inspector, or
the chat in Editor mode) and the settings gear (`AppState.openSettings`: the
profile page on the last settings tab). Project, branch, approval mode and
model are at the composer. ⌘⇧M and the palette open the model picker there:
in the editor's chat, or on the Chat tab. When space runs out the search field narrows,
then the pill drops the chat's title and the switch its titles; the field
becomes a magnifier icon last.

**Welcome**: hero "Context" + one-line pitch, big "Open a project…"
button, recents grid (name, path, last opened; hover Remove; pinned first;
context menu Pin/Unpin; a folder opened for the first time gets its card
at once, and while a project opens and indexes a `ProgressRing` takes the
folder's place with "Opening…" / "Indexing 42%" in the footer), the
*Connect a model* card when `needsAPIKey`
(below), backend status footer, drop target.

**Connect a model card** (Welcome and EmptyChat when `appState.needsAPIKey`):
base URL + model name (read-only, from `config.model`), a `SecureField`
labelled with `config.model.apiKeyEnv`, *Save* → `KeychainStore.set` then
`restartBackend()` (disabled with "Finishes after the running task" while any
project is running), link "Open Settings → Model".

**Empty chat** (`EmptyChatView`, shown while the draft session has no
transcript): `HalftoneHeader` along the top, then a column of at most 760 pt a
little over the middle: the logo mark, "Where should we begin?" (20 medium),
the composer and three starter cards side by side (icon, title from the
kind, the prompt in two lines), rows under each other where that gets too
tight (`ViewThatFits`). They are `Button`s that insert the prompt and focus
the composer; pulsing shapes while `suggest/starters` runs. Below: the
Connect a model card when `needsAPIKey`. Indexing shows in the composer's
strip, only while it runs or has failed.

**Chat** (`ChatView`): the committed items become rows through
`TranscriptLayout`: reasoning, tool groups, answered approvals and run notes
between two messages are one **activity line**; messages, agents, pending
approvals, notices and outcomes are rows of their own. While a run is going
its latest activity is the layout's `tail`, which `LiveTurnView` draws in one
line with what still streams. The layout reads only the items' kinds, once per
committed change, never per token; `TranscriptRow` is equatable, so a
committed event redraws only the rows it changed.
`ScrollView { VStack { TranscriptRows(entries[window]) ; LiveTurnView } }.tailWindow(...)`
(rows in a `TailWindow` of pages of 20, at most 60; a find match
outside it loads a page around it, "Jump to latest" the newest page), `contentMaxWidth`; centred day separators
("Today / Yesterday / Oct 12") when consecutive items differ in calendar day;
auto-follow while streaming unless the user scrolled up ("↓ Jump to latest"
pill); ⌘F find bar (count, ↑↓, highlight); a one-line notice "This chat was
started with <session.model>; new messages use <project.model>" when they
differ (once per selection); an **action row** under the last item when
`status` is `.finished(.failed|.cancelled|.blocked)` or `lastError != nil`:
*Retry* (re-sends `transcript.lastUserText`), *Continue* for blocked (sends
"Continue with the unresolved items"), *Open Settings → Model* when the
error kind is `provider_auth`; composer docked at the bottom; queue row above
it when `queued` is non-empty.

- **User message**: right-aligned card like the input box (`chatCard`: at
  most 440 pt, the whole width in a narrow chat, 16 radius, 14 pt text on
  22 pt lines). The "Attached files" list the composer appends to the text
  shows as chips inside the card (click opens the file); text of more than
  about 17 lines folds to 12 with *Show more*. On hover the time and a pencil
  (Edit message, shown when `turn.isRewindable` and `appState.canRewind(chat)`)
  appear in the space under the card,
  context menu Copy / Resend / Edit message… / Undo from this message….
  Runtime messages (`isRuntime`) render as a muted notice instead. Editing
  (`chat.editingTurnId == turn.id`) swaps the card for a `TextEditor`
  (accent border) with the caption "Sending removes the reply and
  everything after it.", *Cancel* and a prominent
  *Send*; Esc cancels (AppCommands' monitor), ⌘⏎ submits
  (`primaryAction` → `submitEdit`).
- **Rewind sheet** (`RewindSheet`, `.sheet(item: $appState.rewindRequest)`
  on `ChatView`): "Edit this message?" / "Undo this turn?" with the quoted
  message, a `surfaceRaised` card saying what goes ("This message, its
  reply and N later messages are removed.", "N files changed since then:"
  + up to 8 mono paths, "+ N more"), a hint line, then *Cancel* (Esc),
  *Keep files* and *Revert files* (default when `turn.hasSnapshot`; without
  a snapshot only *Keep files*, the hint turns `warning`). Both call
  `performRewind` (`session/rewind`, reload history, refresh git, then
  re-send the edit or put the undone text back into the composer).
- **Assistant message**: markdown, plain on the page (14 pt on 22 pt lines);
  hover toolbar (top-right) with `CopyButton` (raw markdown) and time unless
  the run's footer follows; context menu Copy as Markdown / Copy as plain
  text / Report response…. Report is there for the chat's last reply
  (`Transcript.lastReplyId`, not while a run is going) when routed through
  ModelGateway, also in the footer's "…": a popover with a reason
  (`ResponseReportReason`) and an optional note sends `gateway/report` for
  the turn's `taskId` + `step`, which covers every request of the exchange;
  the gateway counts it against the channel that served it. Reported
  messages read *Reported* for the rest of the session.
- **Activity line** (`ActivityView`, 22 pt, `textTertiary`): "Thought for 4s,
  read 5 files ›", "Ran python3 -m unittest, 14 passed ›" (`ActivitySummary`,
  every word from the steps; failures in `danger`). While it runs: a 12 pt
  accent spinner and the current step ("Editing services/api/app.py"), with
  the seconds after ten. While text streams the line above it is already in
  its finished form and "Writing" stands below, where the next step or the
  footer lands: nothing moves when a live piece is committed (the self-test's
  `04b-chat-states` measures it). A click opens the steps: reasoning, tool
  rows, answered approvals, run notes; what is open is kept in
  `ActivityMemory` across commits and unloading.
- **Tool timeline** (behind an activity line, and in the Agents tab): one row
  per call: icon, verb + target ("Reading src/app.rs"), line counts; a row in
  flight shows the spinner in its icon slot; failed rows tint
  the icon `danger` and say "failed" in the summary. Clicking a row toggles
  its card (`ToolOutputView`): `codeBackground`, 12 radius, two segments top
  left — *Arguments* (pretty-printed `JSONValue`, JSON highlighter, label
  "JSON"; `apply_patch` edits render `old`/`new` as a mini diff) and *Output*
  (label JSON / stdout / diff / text) — default Output when present,
  Arguments while running; `CopyButton` top right; monospace `LineList`
  capped at 400 lines / 32 KB with footer "+ N more lines · Open full
  output" (sheet with a read-only `NSTextView` and Save…); max 320 pt tall
  then scroll; "+ 12,480 more characters" when the backend truncated. Rows
  and chips whose target is a path get a context menu: Show in Changes,
  Reveal in Finder, Open with Default Editor, Copy Path
  (`appState.reveal(path:in:)`). Last row "Stopped" / "Failed" /
  "Blocked" when the group ended that way; a normally finished group has no
  ending row.
- **Approval card**: a card like the input box, tool name + risk chip, summary,
  details in a code block (max 240 pt), reason in `textSecondary`; buttons
  right-aligned: *Deny* (plain, ⌘⌫), *Approve for session* (bordered),
  *Approve* (accent, ⌘⏎ when this chat is selected). Esc never answers an
  approval. Once answered it is a step of the activity line ("Approved · run: cargo test").
  Respond failures render inline on the card.
- **Validation**: no row of its own; a `run_validation` call is an ordinary
  step in the tool timeline.
- **End of a run** (`OutcomeCardView`): how it ended unless completed, the
  summary unless it repeats the reply, the **changes card** ("3 files changed
  +64 −5", Undo, Review, a row per file: click → Editor, ⌘-click → default
  editor, path context menu), "Still open" bullets, "Checked with cargo test,
  passed ›", then the footer: Copy, Retry (the chat's last run), "Opus 5.6 ·
  42s · 19.6k tokens" and "…" (finish time, steps, calls and cost, Copy as
  plain text, Undo this turn…, Report response…). Line counts are summed from
  the run's `write_file` / `apply_patch` calls, its agents' included; a file
  changed by a command or overwritten has none, and then there is no total.
  Undo is `AppState.undo` on the run's message (`RewindSheet` asks), shown
  when a snapshot exists. The model is known for runs of this app session
  only (`ChatState.runModels`): the history does not record it.
- **Agents** (`AgentTimelineView`): the Ultra tier's sub-agents as one card
  per `spawn_agents` call — header "3 agents, 2 running ⌄" with the
  elapsed time, one row per agent (spinner / check / x icon, name, mode chip
  Explore / Implement, second line with the current tool or verdict, time). Clicking a row opens
  the agent in the Inspector Agents tab (`AppState.showAgent`, which sets
  `ChatState.inspectedAgentId`); the inspected row stays highlighted. Searchable like tool groups; exported to markdown as a
  `<details>` block. Agents deployed with `background: true` keep working
  while the lead does; `send_input` to an agent that has reported starts a
  follow-up turn, announced by a new `agent_started` with the same agent
  id, so it shows as a new row whose objective is the follow-up message.
  Agents outlive the lead's turn (only their running turns stop with it),
  so that row can appear in a later turn's card.
  `wait_agents`, `read_agent` and `close_agent` are ordinary tool rows.
- **Notice**: 13 pt `textTertiary`; consecutive notices coalesce; noisy
  lines (task boundary, checkpoints) sit behind a disclosure, or with the
  activity around them; an error is `textPrimary` with a `danger` sign.
- **Narrow chat** (`isCompactChat`, the editor's 368 pt pane): 16 pt margins,
  cards at full width, fewer chips, tables of more than three columns scroll.

**Composer**: `surface`, hairline, 16 radius, shadow; `ComposerTextView`
(NSTextView wrapper, below) grows to 8 lines from about three on the home
screen ("Ask anything…") and two in a chat ("Ask for a follow-up…");
attachment chips above the text (`AttachmentRow`, `Composer/AttachmentViews.swift`):
files and folders dropped anywhere on the card (the card's `.onDrop` wins
over the window's open-as-project drop; the text view's `FileDropTextView`
takes file drags itself instead of pasting paths) or picked from the + menu
become `ComposerAttachment`s (`ChatState.attachments`,
`AppState.pendingAttachments` for the empty state); each chip shows the
Finder icon (image thumbnail for images), the name and ×, click reveals it
in Finder, and a 350 ms hover floats `AttachmentHoverCard` under it through
`HoverCardPanel`: name, "PDF · 2.3 MB · 12 PAGES" meta line and
the start of the content (text lines, PDF page text, image, folder entries)
fading out; ⌘V attaches too (`FileDropTextView.paste`): files copied in
Finder, and an image or PDF on the pasteboard with no text (a screenshot,
"Copy Image", pages copied from Preview) saved by `PastedFiles` under
`~/Library/Application Support/ContextAgent/Pasted Images` (chip "Pasted
image" / "Pasted document"; files older than 30 days are pruned). On send
they are appended to the prompt as an "Attached files:" list of
repository-relative (else absolute) paths (pasted files excepted), and
`AttachmentUpload.prompt` adds content the model can read to `task/run`:
images as `images` (PNG/JPEG/GIF/WebP up to 4 MB and 2048 px as they are,
anything else macOS decodes as a downscaled copy), PDFs and Word/RTF/ODT
documents as their extracted text in `files` (named after the original; a
PDF without a text layer as images of its first 5 pages), other UTF-8 text
files outside the project as `files`; folders, in-project text files and
other binaries stay references only. A warning line shows over the chips
when models.dev says the current model takes no images. Queued prompts and
`UserTurn`s keep their `images`/`files` (Retry, Resend, edits and undo
carry them; edits put pasted ones back as chips), and the user bubble
shows image thumbnails;
bottom row: `+` (menu: Attach files… (`NSOpenPanel` → chips), Clear), spacer,
the **model chip** "Opus 5.6 High ⌄" (logo, model, effort; opens the picker;
the name shortens first where the card is narrow), send button (30 pt
`accent` circle, dimmed while there is nothing to send; a stop square while
this chat runs; a clock while the project is busy with another chat).
Attached under the card, `ComposerStrip`: the **project** menu (open
projects with their worktrees, up to five recent ones, Open another folder…,
Reveal in Finder, Copy path; chosen on the home screen, the draft moves to
the other project), the **branch** menu (`BranchMenu`, shared with the
Changes page: local branches, those only on a remote, New branch…; its
entries are off while the project runs, since `git/checkout` refuses then;
absent without a git repository), the index
while it is built ("Indexing 120/310") or has failed (a click rebuilds it),
and at the right the **permissions** menu Ask · Auto · Bypass
(`PermissionProfileOption.menu`; the TUI's `/approval` names, mapped to
`approval_required` / `workspace_autonomous` / `bypass_permissions`, sent
with `permissions/set`; Bypass is tinted `warning`). With `isCompactChat`
the strip has no project name and the index only an icon.
After a run completes (nothing queued, Settings → General → "Suggest a
next message" on) the app calls `suggest/next`; while the composer is empty
the answer is shown as grey ghost text with a `→` hint, and → inserts it as
real (undoable) text. Typing, sending or a new run clears it.
Return sends; Shift-Return newline; ⌘. cancels. While this chat runs,
Return **steers** the running turn (`task/steer`; `ChatState.steering`, row
"Steering · N" until the `steered` event moves the message into the
transcript) and ⌘Return **queues** the text for after the run
(`ChatState.queued`, row "Queued · N" above the composer with × per item,
click to edit). A steer the run refuses (it is ending) is queued first; one
the run never read (cancelled, failed) goes to the front of the queue on
`task/finished`. The composer is focused on new chat, after send, after selecting a
session and after any popover closes (`appState.composerFocusToken`).

```swift
struct ComposerTextView: NSViewRepresentable {           // V4, in ComposerView.swift
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    var focusToken: Int
    var onSend: () -> Void
    // makeNSView: NSTextView.scrollableTextView(); drawsBackground = false; isRichText = false;
    // allowsUndo = true; font 14; textContainerInset (0, 6); no quote/dash substitution;
    // Coordinator: NSTextViewDelegate — textDidChange → text + measure();
    // doCommandBy insertNewline: if hasMarkedText() return false (IME commits);
    //   Shift held (NSApp.currentEvent?.modifierFlags.contains(.shift)) → insertNewlineIgnoringFieldEditor, return true;
    //   else onSend(), return true.
    // updateNSView: sync text when different; when focusToken changed → window?.makeFirstResponder(tv).
    // Parent frames height to min(max(measuredHeight, 74 at home / 50 in a chat), lineHeight * 8 + 12).
}
```

**Model picker** (`ModelPicker`, 280 pt wide, in a borderless child panel that
takes the keyboard, `ModelPickerPanel`; under the composer's card on the home
screen and over the chip in a chat, wherever there is room): search field auto-focused, "Recent"
section (three at most; per base URL, promoted on successful switch only) then the list
(grouped by prefix before the first `-`/`/` when > 12 entries), current
checked, fuzzy match with highlighted substrings, ↑↓ + Return, a
trailing row "Use “<typed>” as the model name" when nothing matches; Braille
spinner while loading; on `models/list.error` the error line + *Refresh*
while still listing current + recents + typed row; choosing a model
closes the picker and switches in the background (the composer chip shows
"Switching…", send disabled); a failed switch, or a model the probe rules
out for agent runs, comes back as a toast; choosing the current model
again re-runs the switch (and so the probe) unless it last passed; each row has the lab's logo;
switching while a task runs is allowed (the
running turn keeps its model, the next turn uses the new one; the server
clones the provider at run start). Return inside the picker/palette never
reaches the composer.
Under the list, **Effort** (`EffortSection`): the model's own values from
models.dev (`ModelsDevInfo.effortLevels`; Low / Medium / High when it does
not list the model) and Ultra (deploys agents) as stops of a slider, Auto as
a switch. Drag, click, or Tab and then the arrow keys, Home, End, and Space
for Auto; adjustable for VoiceOver. `EffortSelection` writes
`model.reasoning_effort` (`config/patch`, all projects) when a drag ends or
the keys have rested. Ultra is `Theme.ultra` on the slider and the chip.

**Editor mode** (⌘4 or the switch; `EditorModeView`, everything under the top
bar): a 44 pt icon rail (Files, Search, Changes with a count, Terminal at the
bottom; a click on the selected icon closes its pane) · the left pane
(`appState.editorPanel`, 228 pt: `FilesTab`, `SearchPane` for ⌘⇧F, or
`ChangesSidePane`, the Changes page's list and commit box, whose files open
in the editor) · the open files over a terminal (176 pt, the project's
shells) · the selected chat (`EditorChatPane`, 368 pt,
`appState.editorChatVisible`, `\.isCompactChat`) · a 26 pt status bar. The
panes resize with `ResizeHandle` and `Preferences` keeps their sizes; in a
narrow window the chat gives way first. Choosing, starting or sending a chat
stays in the editor (`showChat()`); choosing a project goes to its chat, and
only at launch does a project left in the editor reopen there. An agent row
goes to Agent mode, which has the Agents tab.

**Editor** (`EditorView`, state in `App/EditorState.swift`): the
project's open files (`AppState.editors[projectId]`, an `EditorWorkspace`
of `EditorDocument`s) as tabs over a breadcrumb and a `CodeEditor` — a TextKit 1
`NSTextView` beside an `EditorGutter`, tree-sitter colouring (in code only
keywords, literals, types and function definitions; calls and properties keep
the text's colour), else line-based colouring from
`SyntaxHighlighter` (re-run for the edited paragraphs only), the file's own
indentation on ⏎ / ⇥, undo, find bar. The status bar shows the branch, the
symbol under the cursor (`symbols/find {mode: exact}`; ⌘-click an identifier
opens its definition), Ln/Col, indentation and language. A tab keeps its
cursor and scroll position while another tab or Agent mode is on show
(`EditorDocument.place`); an unsaved one has a dot for its ×. Files open from
the Files pane (click), a click on chat file chips, and from "Open in Editor"
in every file context menu (`PathAction.openInEditor`), loaded with
`file/read` (its `hash` is kept). ⌘S / Save → `file/write` with
`expected_hash`; a `conflict` shows a banner with Reload · Overwrite; a
truncated read is read-only. Clean documents re-read themselves when the
project's git status changes (the agent edited the file); edited ones keep
their buffer. Closing an unsaved tab asks Save · Don't Save · Cancel (⌘⇧W
closes the selected one); a tab's context menu has Close · Close
Others · Close Tabs to the Right, asking once about every unsaved file it
would close. Auto save (Settings → General → Editor, or File →
Auto Save; `Preferences.editorAutoSave`) works like VS Code's `afterDelay`:
on, an edited document is saved a second after the last edit, turning it on
saves every edited one, and closing an edited tab saves instead of asking. A
conflicted document is never auto-saved. Images (`png jpg gif webp heic tiff bmp svg ico
icns`) and PDFs open in viewers straight from disk (`MediaViews.swift`:
fit / 100% over a checkerboard with format · pixels · bytes; PDFKit with
page count); a file `file/read` refuses as binary gets a placeholder with
"Open with Default App".

**Change marks** (`EditorGutter`, `ChangeTracker`): a 2 pt bar between the
line numbers and the text for lines that differ from the last commit, green
for added and blue for edited ones, and a small red wedge where lines were
deleted. Its tooltip says what was there, its menu has Go to next change · Go
to previous change · Undo this change (one step for ⌘Z). There is no call for
a file's committed text: `CommittedFile` takes the unstaged and then the
staged `git/diff` of the path back from what `file/read` returns, and gives up
when they do not fit. It is fetched again when `gitStatus.head`, the file's
status or its hash changes; the buffer is compared with it 120 ms after the
last keystroke. Coming back to the app or the text asks for `git/status`, as
a commit in a terminal announces itself nowhere. Files the last commit does
not have (untracked, ignored, new, renamed), files in conflict, truncated ones
and those over 1 MB have no marks. Measures (design): numbers end at 44 pt,
bar at 54, text at 68; lines are 20 pt high.

Completion ("type sense"): a borderless child `NSPanel` under the word.
With a language server for the file's language (`lsp/open` on load finds
one from `ctx_lsp::ServerCatalog`; the status bar shows "Rust ·
rust-analyzer"), the buffer is synced with `lsp/change` (200 ms debounce,
flushed before every request) and the popup lists `lsp/completion` items
after one identifier character or a trigger character (`.`, `::`), with the
server's detail and its replace range honoured; the status bar shows the
`lsp/hover` signature of the identifier under the caret, ⌘-click uses
`lsp/definition`, and `lsp/diagnostics` are drawn as dotted underlines
(error / warning / info colours, message as tooltip) with counts in the
status bar. Without a server the popup lists, after two characters, the
index's symbols whose name starts with the prefix (`symbols/find {mode:
prefix}`, same-file first, signature or kind and path), definitions found
in the buffer itself by their keyword (`fn` `def` `class` `struct` `let` …,
so unsaved ones count), the language's keywords and words already in the
buffer. ↑ ↓ move, ⏎ / ⇥ insert, Esc or moving the caret away dismisses.

**Inspector** (320 pt): tab *Run* — flat sections between hairlines, each a
view that reads only its own state, so streaming text redraws none of them:
- **Backend** (`BackendSection`): only while it is starting, failed,
  disconnected or, on a host, older than the app; with Retry / Choose
  binary…, or Reconnect / Install ctx / Update ctx. Otherwise its status,
  settings and log are in the Backend details sheet (the model's "…" menu, or
  a right click anywhere in the tab);
- **Model** (`ModelSection`): the project's model with what models.dev and
  ModelGateway know. Rows still loading keep their place with a placeholder
  (`ModelsDevCatalog.isLoading`), rows without a value are left out;
- **Context** (with a chat): `ContextStats` as one bar over the window and a
  legend; "…" has Compact conversation;
- **Changes** (git projects): "4 files on main", counts, Commit…; "…" has
  Open Changes, Push…, Pull and, on a worktree, Merge into …;
- **This run** / **Last run**: state, time (a `TimelineView` around that text
  only), steps, tool calls, tokens, cost, the pending approval or last error.

Tab *Files* —
the selected project's tree (`ProjectState.fileTree`), read from disk folder
by folder as it expands (`.git` and `.DS_Store` hidden), changed files tinted
with their status letter and their folders dotted, reloaded on every git
status change; a click opens a file in the default editor, the context menu
has Show in Changes · Open · Reveal in Finder · Copy Path; tab *Terminal* — the selected project's `TerminalWorkspace`
(App/TerminalSession.swift): a horizontally scrolling strip of shell tabs
(title from OSC 0/2, close on hover, "+" at the end of the list) over the
selected `TerminalSession`'s embedded SwiftTerm `LocalProcessTerminalView`
(SwiftPM, pinned below 1.12 because later releases need the Metal toolchain).
Each session is the login shell in the project root; views outlive tab
switches, a shell that exits closes its tab, and closing the project hangs
them all up; tab *Agents* — a strip with one tab per sub-agent of the
selected chat (`ChatState.allAgents`, status icon or spinner + name) over
the selected agent's view: header (status, name, mode chip, current step,
time), brief, its own `ToolTimelineView`, the line it is writing while it
runs, and its report (markdown, unresolved bullets, usage footer). With no
agent picked it follows the latest running, else latest, agent; tab
*Browser* (rightmost) — the selected project's `BrowserWorkspace`
(App/BrowserWorkspace.swift): a toolbar (back, forward, reload / stop,
address field that also searches, open in the default browser) with a thin
progress bar over a long-lived `WKWebView` that keeps its page across tab
switches and goes with the project when it closes. The agent's `browser`
tool (docs/desktop-protocol.md "The browser tool") drives the same page:
`AppState.handle(.browserRequest)` hands the action to the workspace, which
runs it (navigation waits for the load; `snapshot` numbers the visible
interactive elements with `data-ctx-ref`; `click`/`type`/`select`/`scroll`
act on those numbers; `evaluate` runs a function body with
`callAsyncJavaScript`; `screenshot` saves a PNG to the temporary folder;
JavaScript dialogs are dismissed and reported) and answers with
`browser/respond`. **The Inspector never switches to the Browser tab for
the agent**: while it works, the tab button shows an accent dot and the tab
itself a "Agent · Opening example.com…" line (kept 4 s after the action).
Pop-ups open in the same view. Actions of concurrent sessions run one after
another. The header switches tabs with
icon buttons whose selection card slides (`matchedGeometryEffect`); the tab
content slides with it. Toast "Details" open an alert with a Copy button.

**Changes tab**: check the files, write a message, commit. Two panes: the
file list (320 pt, down to 256 pt when both sidebars are open) and the diffs.

List pane (`ChangeListPane`), top to bottom:
- header "Changes · 4 files", a spinner with the action in flight
  (`project.gitBusy`), the total "+66 −5";
- **Ready to commit** (a card: git's index; "Leave out all") and **Not
  included** ("Include all", "…": Include all / Discard all…). A row is a
  checkbox, the file name and counts, and "● Edited  folder"
  (`ChangesStatus`). The checkbox stages or unstages (`setIncluded`): the
  tick shows at once (`pendingInclude`) and requests run in order
  (`includeQueue`). A file with both kinds of change (`MM`) is in both
  groups. Hovering a row that is not included shows Discard instead of the
  counts; ↑ ↓ move the selection and Space ticks;
- **Recent commits** (last 8 of `git/log`): age, or "Not pushed"
  (`unpushedCommits`). Context menu: Copy hash / Copy message / Undo commit…
  (latest only);
- **commit box** (`CommitBox`, hidden without changes): the message, "Write
  it for me" (`git/commit_message`; a toast says when the message is the
  heuristic one), and "Commit 3 files to main" (⌘⏎). With nothing ticked the
  button reads "Commit all 4 files to main" and takes everything. Chevron
  menu: Commit 3 files, Commit all 4 files, Add to last commit (amend; an
  empty message keeps the old one), Undo last commit….
  `project.wantsCommitFocus` (the Inspector's Commit… button) focuses it.

Right pane: the **branch bar** (branch `Menu`: Branches, On origin, New
branch…; the sync state in words; Refresh = fetch and reload, Pull with a
context menu for Pull and rebase, Push; no sync text under 400 pt and no
button labels under 520 pt), then `DiffPage`: every change as a card on one
scrolling page. Selecting a file scrolls to its card (`selectChange` sets
`changeScroll`). Card header (`CardHeader`): fold, path, counts, Include, "…"
(`FileMenu`, also the rows' context menu: Leave out / Include, Commit only
this file…, Open in Editor, Open in default app, Reveal in Finder, Copy path,
Discard changes…).

`project.changeCards` (Models/ChangeCard.swift) holds the parsed diffs,
sorted by path so that ticking never moves a card. They load only while the
tab is visible (`changesVisible`), after every `refreshGit`. `DiffPage` is
one TextKit 1 `NSTextView` for all files, so selection and ⌘F cross files;
it draws cards, tints, numbers and markers itself in `drawBackground(in:)`,
long lines wrap, and card headers are hosting views made only near the
screen. Files over 600 changed lines, or past 6000 on the page, start as
"Show 1,800 lines".

Nothing to commit: "Everything is committed" with Undo commit and Push N
commits (or Publish branch). "Not a git repository" and the status error
placeholder remain. Every action goes through `AppState.gitAction`
(GitActions.swift): one backend request under `project.gitBusy`,
`refreshGit` afterwards (also on failure), errors as toasts with Details,
successes as short toasts. Discard always confirms and says what happens:
new files are deleted, a half-ticked file goes back to its ticked version,
the rest to the last commit; ticked files are unstaged first.

`PushSheet(project:)`: the commits about to go and one button; remote,
branch, "Remember this remote" (upstream) and "Overwrite" (force with lease,
red button) under Options. States: publish (no upstream), nothing to push,
rejected because the remote is ahead (offers Pull, then Push again), stale
lease, other errors with git's output, no remote (`git remote add` command
and Check again). `NewBranchSheet`, `CommitFileSheet` (one file, its own
message). Auto-refresh on `file_changed` and `task/finished`.

**Project tab**: 2-column grid of cards: Index (stats, progress before the
first `index/ready`, Rebuild), Git, Validation commands ("None detected —
add [validation] commands to .context-agent.toml"), Languages (bars), Doctor
(Run / Run with probe → sections of label/value with ✓/✗), Memories
("Nothing remembered yet"), Recent tasks ("No tasks yet").

**Settings** (tabs on the profile page, `ProfileView`, next to Account;
there is no Settings window — ⌘,, the palette, the top-bar gear and every
"Open Settings" link call `AppState.openSettings`, which selects the
sidebar's account item and the remembered tab, `Preferences.settingsTab`;
below 720 pt of page width the tab column shows icons only, titles as
tooltips, and the Account tab's usage charts scroll sideways, kept on today):
General — backend binary (detected path,
Choose…, Restart backend), data dir, "Use the context engine" (default on;
off sends `proactive_retrieval: false` with every run), "Developer mode"
(default off; on sends `debug_prompt: true`, and the live `prompt_sent`
event becomes `UserTurn.sentPrompt`: a collapsed "Full prompt" row above the
run's message, `SentPromptView`; not in `session/history`), "Notify when a task
finishes" / "when approval is needed" (default on); Model — base URL, model name, API key env
var, API key (SecureField → Keychain; "Stored in Keychain" / "Not set";
Remove; saving/removing restarts the backend when idle), context window, max
output tokens, reasoning effort, *Probe endpoint* (doctor with probe,
results inline); Permissions — default profile (config/patch) with the five
descriptions, allowed/denied commands; Pricing — three numbers + Clear
("Costs are hidden until pricing is set"); Appearance — System / Light /
Dark.

**Command palette** (⌘K, ⌘⇧F): the top bar's search. Floating 560 pt panel,
search field, results "Chats" (title + the project's task
objectives/summaries from `ProjectState.tasks`, matched snippet, relative
time), "Actions" (New chat, Open project…, Switch model…, Find in files…,
Rebuild index, Toggle inspector, Run doctor, Settings…) and, from two typed
characters on and with a project selected, "Files" (files named like the
query: `files/search`, kept when the query is part of the path or runs
through the file name; name + folder) and "Code" (lines containing it:
`files/grep`; `name:line` + folder, and the line in the monospace font with
the match set off); ↑↓ Return Esc. A file opens in the Editor, a line opens
there with the match selected (`openInEditor(path:line:selecting:in:)`).
The file search starts 150 ms after the last keystroke, the rows of the
answer before stay up meanwhile, and only the answer to the latest request
is shown; the footer says "Searching…" or how many lines matched ("First N"
when the limit cut the search short). `AppState.paletteMode` sets the
order: `.all` (⌘K, the top bar's field) lists Chats, Actions, Files, Code
with up to 12 lines, 3 per file; `.files` (⌘⇧F, Find in Files, and the Find
in files… action, which switches the open palette) lists Code, Files,
Chats, Actions with up to 60 lines, 5 per file, in a 640 pt panel whose
field says "Find in files…" and starts with the text selected in the focused
text view (`AppState.paletteSeed`); there Return waits for a search under
way, so it opens the first match and not the chat listed before it arrived.
⌘⇧F again closes it; ⌘K from Find in Files switches back to `.all`.

**Find in text** (⌘F, `Components/TextFind.swift`): the text views that show
a file (`CodeEditor`), the diffs (`DiffPage`) and a tool's full output carry
`TextFind.identifier` and use AppKit's find bar (`usesFindBar`: next /
previous, options, and Replace in the editor). `AppCommands.find` shows the
bar of the focused one, else of the Editor or Changes tab's text view
wherever the focus is (`TextFind.notification`), else of the text in the
sheet that is up; on every other tab it is Find in Chat. The bar lies over
the top of the clip view and insets its content: `TextFind.show` keeps text
that was at the top below it, and the diff's gutter is laid out beside the
text only (`DiffContainerView.gutterFrame`).

**Opened from outside** (`AppState.openExternal`, called by
`AppDelegate.application(_:openFiles:)` and `onOpenURL`): Info.plist's
`CFBundleDocumentTypes` offer Context in Finder's Open With for text and
source files (by content type, and by extension for languages macOS has no
type for), images, PDFs and folders, always at rank Alternate. A folder
opens as a project. A file opens in the Editor tab of the open local
project that holds it (the deepest root); otherwise its repository — or,
outside any repository, its folder — is opened as a project first, without
`init_git`, and never when that folder is the home folder, one above it or
a top-level one (a toast says to open the folder as a project). Paths that
arrive before the backend is up wait in `pendingExternalURLs` and open at
the end of `startBackend`.

## State and data flow

```
BackendProcess ──lines──▶ RPCConnection ──notifications──▶ BackendClient.onNotification
                                                              │ (main actor)
                                     AppState.handle(_:) ─▶ ProjectState ─▶ ChatState.apply(_:)
```

### Declared types

```swift
enum SidebarItem: String { case welcome, chat, changes, project }               // AppState.swift
enum BackendFailure: Equatable { case notFound(searched: [String]), incompatible(found: String, detail: String), exited(code: Int32, tail: String), transport(String) }
enum ConnectionState: Equatable { case connecting, ready(InitializeResult), failed(BackendFailure) }
struct RunProgress: Equatable { var state: ExecutionState; var step: Int; var startedAt: Date }   // ChatState.swift
enum ChatStatus: Equatable { case idle, loadingHistory, running(RunProgress), finished(TaskStatus) }
enum Unseen: Equatable { case finished(TaskStatus), approval, error }
struct LogLine: Identifiable { let id: Int; let date: Date; let text: String; let level: String }
```

### `AppState` (App/AppState.swift) — `@MainActor @Observable final class`

```swift
var connection: ConnectionState
var config: InitializeResult?
var projects: [ProjectState]
var selectedProjectId: String?
var selectedSessionId: String?            // nil → EmptyChatView
var sidebarItem: SidebarItem
var sidebarVisible: Bool; var inspectorVisible: Bool; var inspectorTab: InspectorTab (.run, .files, .terminal, .agents, .browser); editors: [projectId: EditorWorkspace] (App/EditorState.swift); browsers: [projectId: BrowserWorkspace] (App/BrowserWorkspace.swift); var browserDriven: Bool  // the agent is acting in the selected project's browser
var paletteVisible: Bool; var modelPickerVisible: Bool
var composerFocusToken: Int               // bumped by newChat, send, select(session:), popover dismissal
var pendingDraft: [String: String]         // projectId → draft for the empty state
var needsAPIKey: Bool { (config?.model.apiKeySet == false) && config?.mock != true }
var pendingApprovals: [(chat: ChatState, request: ApprovalRequest)]   // across projects
var attentionCount: Int                    // unseen chats + pending approvals → dock badge
let preferences: Preferences; let toasts: ToastCenter; let backend: BackendClient
var selectedProject: ProjectState?; var selectedChat: ChatState?

func startBackend() async                  // locate → environment → spawn → initialize → protocol check → reopen projects
func restartBackend() async                // stop, startBackend, project/open for every open project, sessions/list for the selected one
func chooseProject() async                 // NSOpenPanel (directories only) → openProject(url:)
func openProject(url: URL) async
func closeProject(_ id: String) async
func select(project id: String)
func select(session id: String?) async     // loads history only when transcript.isEmpty && status == .idle; clears unseen
func newChat()                             // no project → sidebarItem = .welcome
func send(_ text: String) async            // creates the session if needed; queues when the project is busy
func retry(chat: ChatState) async
func cancelRunningTask() async
func primaryAction()                       // ⌘⏎: approve the selected chat's pending approval, else send the draft
func denyPendingApproval()                 // ⌘⌫
func respond(approval requestId: String, in chat: ChatState, decision: ApprovalDecision) async
func switchModel(_ name: String) async throws -> ModelSwitchResult
func refreshModels(force: Bool) async
func setApprovalMode(_ profile: String) async   // permissions/set; appends a .notice to the selected chat
func rebuildIndex() async
func renameSession(_ id: String, title: String) async; func deleteSession(_ id: String) async
var rewindRequest: RewindRequest?; var rewindInFlight: Bool      // the keep-or-revert sheet
func canRewind(_ chat: ChatState) -> Bool     // idle project, history loaded, backend ready
func beginEdit(turn: UserTurn, in chat: ChatState); func cancelEdit(in:); func submitEdit(in:)   // inline edit → rewindRequest(.edit)
func undoLastTurn(); func undo(from turn: UserTurn, in chat: ChatState)                         // ⌘⌥Z / context menu → rewindRequest(.undo)
func performRewind(_ request: RewindRequest, restoreFiles: Bool) async   // session/rewind → loadHistory → re-send / refill the draft
func patchConfig(_ values: [String: JSONValue]) async throws
func reveal(path: String, in project: ProjectState, action: PathAction)   // showInChanges, revealInFinder, openWithEditor, copyPath
func handle(_ n: BackendNotification)
```

`handle` rules: `.event` → the chat for (projectId, sessionId) via
`chat(for:)` (created if unknown, e.g. a run started by the TUI); `.taskFinished`
→ `chat.finish(f)`, mark `unseen`, notify, refresh git status, then dequeue
(if any chat of that project has a non-empty `queued`, send the first item
of the finished chat first, else of the earliest-queued chat — never after a
`provider_auth` error); `.indexProgress`/`.indexReady` → project; `.log` →
Inspector Log (+ a single toast when `level == "error"`); `.browserRequest`
→ the project's `BrowserWorkspace.perform` then `browser/respond` (never a
tab switch; a project that is not open answers `ok: false`); `.questionRequest`
→ `chat.pendingQuestion` (the `QuestionCardView` above the composer;
answered with `respond(question:in:answers:message:)` → `question/respond`,
*Skip* sends neither answers nor message, and text sent from the composer
while the question waits becomes its `message` instead of a steer; cleared by
`finish`); `.exited(code, tail)`
→ for every chat in `.running`: `finish(TaskFinished(status: .failed, error: "Backend exited (code N)"))`,
clear `pendingApproval`, close the open tools group with `.stopped`;
`connection = .failed(.exited(...))`; toast "Backend stopped" with Details;
unless the exit followed `stop()`, `restartBackend()` once after 1 s.

Unseen/attention: `ChatState.unseen` is set by `apply`/`finish` when
`appState.selectedChat !== self || !NSApp.isActive`, cleared by
`select(session:)` and on `didBecomeActiveNotification`; the dock badge is
`attentionCount`.

Error routing: user-initiated RPC failures (open project, rebuild,
rename…) → toast 5 s with Details; anything tied to a chat (`task/finished
.error`, model switch failure, approval respond) → inline in that chat /
picker; connection failures → sidebar card + Welcome panel; `log`
notifications → `backendLog` (+ one toast for errors). `ToastCenter` dedupes
identical messages within 10 s.

Notifications (`TaskNotifier`, guarded by `Bundle.main.bundleIdentifier != nil`):
request `.alert .sound .badge` lazily on the first finished task; post
"Task completed/failed/blocked · <chat title>" on `task/finished` and
"Approval needed: <summary>" on `approval_requested` when
`!NSApp.isActive || chat !== selectedChat`; `userInfo = {projectId, sessionId}`;
the delegate selects project + session and activates the app.

### `ProjectState` — `@MainActor @Observable final class`, `Identifiable`

```swift
let id: String; var info: ProjectInfo
var sessions: [SessionSummary]; var sessionsLoading: Bool
private var chats: [String: ChatState]; func chat(for sessionId: String) -> ChatState
var indexProgress: IndexProgress?; var lastIndexReady: IndexReady?
var gitStatus: GitStatus?; var gitError: String?; var selectedChangePath: String?; var diff: GitDiff?; var diffLoading: Bool
var runningSessionId: String?; var isRunning: Bool { runningSessionId != nil }
var models: ModelCatalog; var switchingModel: String?
var doctor: DoctorReport?; var doctorRunning: Bool
var memories: [MemoryEntry]; var tasks: [TaskSummary]
var lastTab: SidebarItem; var unseenCount: Int
```

### `ChatState` — `@MainActor @Observable final class`, `Identifiable` (`sessionId`)

```swift
let sessionId: String; let projectId: String
var summary: SessionSummary
var transcript: Transcript                    // committed items
var live: AssistantTurn?                      // the streaming assistant turn (not yet in transcript)
var liveTools: ToolGroup?                     // the open tool group of the current run
var status: ChatStatus
var usage: TokenUsage?; var costUsd: Double?; var contextStats: ContextStats?
var pendingApproval: ApprovalRequest?
var draft: String; var queued: [String]
var changedPaths: Set<String>
var unseen: Unseen?
var lastError: String?; var lastErrorKind: String?
var log: [LogLine]
var pendingUserItemId: String?               // the optimistic user item appended by send()
var editingTurnId: String?; var editingText: String   // the user item edited in place
func loadHistory(_ h: SessionHistory)
func apply(_ event: AgentEvent)              // TranscriptReducer
func finish(_ f: TaskFinished)
```

Delta coalescing: `model_text_delta` / `model_reasoning_delta` append to a
pending buffer flushed into `live` at most every 33 ms (`Task.sleep`), so
views observing `live` redraw ~30×/s and the committed `transcript` never
changes during streaming. `live` is committed to `transcript` on
`model_response`; `liveTools` on `task_completed` / `finish`.

`TranscriptReducer` rules:

1. `task_started` → if `pendingUserItemId == nil` append `.user(objective)`
   (a run started elsewhere); `status = .running(RunProgress(state: .preparing, step: 0, startedAt: now))`;
   append a log line. Reset `live`, `liveTools`.
2. `state_changed` → update `RunProgress.state`; log line.
3. `model_request_started` → `step`; commit a non-empty `live` to the
   transcript first; `live = AssistantTurn(step:)`.
4. `model_reasoning_delta` → buffer into `live.reasoning`, `isThinking = true`,
   `thinkingStarted` on first delta.
5. `model_text_delta` → buffer into `live.text`; `isThinking = false`,
   `thinkingDuration` set once.
6. `model_response` → flush buffers; `live.text` = final text when present
   (authoritative); `isStreaming = false`; commit `live` to the transcript
   unless it is empty (no text, no reasoning) — then drop it. `live = nil`.
7. `tool_call_started` → `liveTools` created if nil (after committing
   `live`); append `ToolCallItem(status: .running)`; log line "→ name args".
8. `tool_call_finished` → mark the call succeeded/failed, summary,
   duration; log line.
9. `tool_call_output` → attach `ToolOutput` by `callId`.
9a. `agent_started` → commit `live` and `liveTools`, then append an
    `AgentRun` to `liveAgents` (an `AgentGroup`, created on the first
    agent). `agent_progress` → the inner event is applied to that agent's
    own row (`applyAgentEvent`: tool calls / outputs / `file_changed` /
    streamed text as `liveText`; approvals are re-dispatched to the lead
    reducer, whose request id (`approval_call_0@agent-…`) maps back to the
    agent's tool row). `agent_finished` → status, report, files; the group
    is committed as `.agents` once every agent has reported, and closed as
    `.stopped` by `task_completed` / `finish`.
10. `approval_requested` → `pendingApproval = request`; append
    `.approval(pending)` to the transcript (committing `liveTools` first so
    order is preserved, then reopening a fresh group for later calls);
    `unseen = .approval` when not visible; notify.
    `approval_resolved` → mark the item resolved; clear `pendingApproval`.
11. `validation_finished` → log line only (the call is already in `liveTools`).
12. `file_changed` → `liveTools.filesChanged.insert(path)`; `changedPaths.insert(path)`.
13. `checkpoint` / `warning` → `.notice` (coalesce consecutive; "task
    boundary" warnings go to `detailLines`); log line.
14. `usage` → `usage`, `costUsd`. `context_compiled` → `contextStats`; log line.
15. `task_completed` → commit `live` and `liveTools` (terminal `.done` /
    `.stopped` / `.failed` by status); append `.outcome`; `status = .finished(status)`.
16. `finish(f)` with `error` → `.notice(error, isError: true)`;
    `lastError`, `lastErrorKind`; `status = .finished(f.status ?? .failed)`;
    `liveTools` closed with `.failed`. Always clears `pendingApproval`.
    `unseen = .finished(status)` / `.error` when not visible. `f.messageId`
    / `f.snapshot` are stamped onto the newest user item that has no
    `messageId` yet (`UserTurn.messageId`, `hasSnapshot`): that is what
    makes the message editable / undoable (`isRewindable`); history gives
    every user item its id and `snapshot` flag from `messages`.

`loadHistory` rebuilds the transcript from each turn: append the user
message(s) from `messages` (kind `user`, `runtime` flag → `isRuntime`) with
their `created_at`, replay `events` through the reducer with the event date
set from the surrounding records, then fill tool outputs from
`messages[kind == tool_result]` by `call_id` (`is_error` from the message)
and use `outcome` when present. Reasoning is not persisted, so history has
no Thinking rows. The reducer takes an optional `date:` so history items
carry their real timestamps.

### `BackendClient` (Backend/BackendClient.swift) — `@MainActor final class`

```swift
enum State: Equatable { case stopped, starting, running(pid: Int32), failed(String) }
var state: State
var onNotification: ((BackendNotification) -> Void)?   // delivered on the main actor
var stderrLog: [String]                                 // last 500 lines
func start(binary: URL, environment: [String: String], dataDir: URL?, mock: Bool) async throws -> InitializeResult   // throws BackendError; .incompatible detection: exit before initialize with "unrecognized subcommand" in stderr, or protocol_version != 1
func stop() async                                       // shutdown → wait ≤2 s → terminate → 1 s → SIGKILL
func initialize() async throws -> InitializeResult; configGet(); configPatch(values: [String: JSONValue])
func projectOpen(path: String, exact: Bool) -> ProjectInfo; projectClose(id:); projectStatus(id:) -> ProjectInfo; indexRebuild(id:)
func sessionsList(projectId:limit:) -> [SessionSummary]; sessionCreate(projectId:title:) -> SessionSummary; sessionRename(projectId:sessionId:title:) -> SessionSummary; sessionDelete(projectId:sessionId:)
func sessionHistory(projectId:sessionId:) -> SessionHistory
func sessionRewind(projectId:sessionId:messageId:restoreFiles:) -> RewindResult   // projectOpen takes initGit: too
func taskRun(projectId:sessionId:prompt:options: TaskRunOptions); taskCancel(projectId:)
func approvalRespond(projectId:requestId:decision:)
func permissionsSet(projectId:profile:) -> ProjectInfo
func modelsList(projectId:refresh:) -> ModelsList; modelsSwitch(projectId:model:) -> ModelSwitchResult
func gitStatus(projectId:) -> GitStatus; gitDiff(projectId:path:staged:) -> GitDiff; fileRead(projectId:path:maxBytes:) -> FileContent
func tasksList(projectId:limit:) -> [TaskSummary]; memoryList(projectId:category:limit:) -> [MemoryEntry]
func doctorRun(projectId:probe:) -> DoctorReport; shutdown()
```

All methods are `async throws` and throw `BackendError`.

Child-process I/O rules (S1): `signal(SIGPIPE, SIG_IGN)` once at launch
(S4); stdout is read with `FileHandle.readabilityHandler` into a `Data`
buffer split **strictly on 0x0A** (never `AsyncLineSequence`, which also
splits on U+2028/NEL); each complete line is decoded as UTF-8 and handed to
the `RPCConnection` actor with an async hop; an empty `availableData` means
EOF → handler set to nil → `stdoutClosed`; stderr is drained continuously
into a ring buffer; writes go through the actor
(`fileHandleForWriting.write(contentsOf:)`, EPIPE surfaces as `.transport`);
`terminationHandler` awaits `stdoutClosed` first, then fails every pending
continuation with `.transport("ctx exited (N)")` and emits `.exited`.
Frames are decoded with `JSONDecoder` into
`struct Frame: Decodable { id: JSONValue?; method: String?; params: JSONValue?; result: JSONValue?; error: RPCErrorBody? }`
so `JSONValue(any:)` is never on the hot path; typed results are decoded
from the `result` subtree with `JSONDecoder` on re-encoded data.

`BackendLocator.locate(preferences:) -> (found: URL?, searched: [URL])`
tries: the user override, `Bundle.main.bundleURL/Contents/Helpers/ctx`,
`…/Contents/MacOS/ctx`, `$CTX_BINARY`, `~/.cargo/bin/ctx`,
`/opt/homebrew/bin/ctx`, `/usr/local/bin/ctx`, then a repository checkout
(`Cargo.toml` + `target/release/ctx` or `target/debug/ctx`) found by walking
up from the bundle path and from the current directory; the first
`isExecutableFile` wins.

`Environment.swift`: `KeychainStore` (legacy keychain only, service
`dev.contextagent.desktop`, account = env var name; `errSecAuthFailed`,
`errSecUserCanceled`, `errSecInteractionNotAllowed` are treated as "not
available"); `LoginShellEnvironment.snapshot()` runs **once**
`/bin/zsh -ilc 'printf "\0__CTX_ENV__\0"; printenv -0'` with stdin/stderr
`nullDevice`, `TERM=dumb`, `CTX_DESKTOP=1`, 5 s timeout then terminate/kill,
parses NUL-separated `NAME=value` after the marker into a cached dictionary
(fallback: `ProcessInfo.processInfo.environment`); `BackendEnvironment.build`
= process environment + every login-shell variable the process lacks (minus
`PWD`, `OLDPWD`, `SHLVL`, `_`, `TERM`, `CTX_DESKTOP`) + PATH = login-shell
PATH, then `~/.cargo/bin:/opt/homebrew/bin:/usr/local/bin`, then the process
PATH (deduplicated) — a Finder launch only has launchd's PATH, so without
this the agent's commands miss pnpm, node and the like — + the API key
variable from Keychain (ahead of the login shell's) when the process does not
export it.

Ad-hoc signing note: with `CODE_SIGN_IDENTITY = "-"` the hardened runtime is
silently disabled and the Keychain prompts after every rebuild (designated
requirement = cdhash); the login-shell fallback avoids the prompt for
developers. A stable self-signed identity via an optional `Local.xcconfig`
is a follow-up, not v1.

## Component and helper API (S2/S3 implement verbatim; V agents call)

```swift
struct BrailleSpinner: View { init(size: CGFloat = 12, tint: Color = Theme.textSecondary) }
struct ProgressRing: View { init(fraction: Double?, size: CGFloat = 16, lineWidth: CGFloat = 2, tint: Color = Theme.accent) }
struct InlineDots: View { init(tint: Color = Theme.textTertiary) }
struct Chip: View { enum Style { case neutral, tinted(Color), badge }; init(_ text: String, systemImage: String? = nil, style: Style = .neutral) }
struct IconButton: View { init(_ systemImage: String, label: String, isActive: Bool = false, size: CGFloat = 16, action: @escaping () -> Void) }
struct SearchField: View { init(_ placeholder: String, text: Binding<String>, kbdHint: String? = nil, onSubmit: (() -> Void)? = nil) }
struct CopyButton: View { init(text: String, label: String = "Copy") }
struct StatusPill: View { init(_ status: TaskStatus); init(running: Bool); init(text: String, tint: Color) }
struct DisclosureRow<Label: View, Content: View>: View { init(isExpanded: Binding<Bool>, @ViewBuilder label: () -> Label, @ViewBuilder content: () -> Content) }
struct EmptyPlaceholder: View { init(systemImage: String, title: String, subtitle: String? = nil, actionTitle: String? = nil, action: (() -> Void)? = nil) }
struct HalftoneHeader: View { init(height: CGFloat = 120) }
struct LineList: View { init(text: String, maxLines: Int = 400, maxBytes: Int = 32_768, highlight: SyntaxHighlighter.Language? = nil, onOpenFull: (() -> Void)? = nil) }
enum Theme { static let canvas, surface, surfaceRaised, sidebar, border, borderStrong, textPrimary, textSecondary, textTertiary, accent, accentSoft, success, warning, danger, codeBackground, codeString, codeKeyword, codeNumber, codeComment, badgeBackground, badgeText: Color
             enum Font { static let title, heading, body, secondary, caption, mono, sidebar: SwiftUI.Font }
             enum Metrics { static let sidebarWidth: CGFloat = 248; inspectorWidth = 320; contentMaxWidth = 760; radiusSmall = 8; radius = 12; radiusLarge = 16 } }
extension Color { static func adaptive(light: String, dark: String) -> Color }   // hex strings
extension View { func card(radius: CGFloat = Theme.Metrics.radius, padding: CGFloat = 16) -> some View
                 func hoverHighlight(radius: CGFloat = 8) -> some View
                 func kbd() -> some View
                 func hairline(_ edges: Edge.Set) -> some View
                 func floatingShadow() -> some View
                 func selectableText() -> some View }
enum Icons { static let logo = "asterisk"; welcome = "hand.wave"; newChat = "plus"; projects = "folder.badge.plus"; changes = "arrow.triangle.branch"; project = "cube"; inspector = "sidebar.right"; settings = "gearshape"; search = "magnifyingglass"; send = "arrow.up"; stop = "stop.fill"; queued = "clock"; attach = "plus"; tools = "sparkles"; model = "asterisk"; copy = "doc.on.doc"; check = "checkmark.circle"; failed = "xmark.circle"; stopped = "stop.circle"; approval = "hand.raised"; validationPass = "checkmark.seal"; validationFail = "xmark.seal"; chevronDown = "chevron.down"; chevronRight = "chevron.right"; folder = "folder"; branch = "arrow.triangle.branch"; pin = "pin"; close = "xmark"; refresh = "arrow.clockwise"; warning = "exclamationmark.triangle"; info = "info.circle"; thinking = "brain"; file = "doc.text"; terminal = "terminal"; memory = "brain.head.profile"; context = "text.magnifyingglass"
             struct LogoView: View { init(size: CGFloat = 22) } }
enum ToolCategory: String { case file, search, shell, git, memory, validation, context }
struct ToolMetadata { let icon: String; let label: String; let category: ToolCategory; let verb: String /* "Reading" */; let pastVerb: String /* "Read" */
                      static func info(for toolName: String) -> ToolMetadata
                      static func pathArgument(for call: ToolCallItem) -> String?   // path / directory / cwd
                      static func rowLabel(for call: ToolCallItem) -> String }       // "Reading src/app.rs"
struct MarkdownView: View { init(_ markdown: String) }
struct CodeBlockView: View { init(code: String, language: String?) }
struct DiffPage<Header: View>: NSViewRepresentable { cards: [ChangeCard], scrollRequest: ChangeScrollRequest?, load, header }
enum SyntaxHighlighter { enum Language { case json, swift, rust, python, javascript, typescript, go, shell, diff, plain; static func detect(_ hint: String?) -> Language }
                         static func highlight(_ line: String, language: Language) -> AttributedString }
struct ToastCenter { func show(_ message: String, kind: Toast.Kind = .info, details: String? = nil) }
```

## Self-test mode (S4: LaunchOptions.swift, UITestDriver.swift)

Launch arguments: `--mock` (start the backend with `ctx serve --mock`; also
`CTX_DESKTOP_MOCK=1`), `--project <path>` (open this folder at launch instead
of the remembered projects), `--autotest <dir>` (run the scripted self-test
and exit), `--binary <path>` (backend override for this launch). Settings →
General also has a "Use mock backend (no API key)" toggle that restarts the
backend. `CTX_DATA_DIR` in the environment is passed through to the child.

The app's own storage is isolated under `--autotest` (`LaunchOptions`,
"Storage"): `Preferences` read and write the
`dev.contextagent.desktop.autotest` defaults suite, emptied at launch, and
recents, hosts and attachment uploads live in `<autotest dir>/support/`
instead of `~/Library/Application Support/ContextAgent`. A run therefore
starts from factory settings and leaves nothing in the user's preferences
(before this, every run's `--project` and the worktree it creates were
remembered as the user's open projects and reopened at their next launch).
`-key value` launch overrides (`-inspectorVisible '<true/>'`,
`-openProjectPaths '(...)'`) still apply; a self-test that needs hosts seeds
`<autotest dir>/support/ssh-hosts.json`. The window frame is not autosaved
in this mode either.

`UITestDriver.run(appState:)` (started from `ContextAgentApp` after the
first window appears when `--autotest` is set): waits for `connection ==
.ready`; opens `--project` (default: the nearest ancestor of the bundle or
cwd containing `Cargo.toml`, else cwd); captures `01-welcome.png`; selects
the project, `newChat()`, captures `02-empty-chat.png`; attaches README.md,
Cargo.toml, docs and crates to the draft, captures `02b-attachments.png`
and renders the first chip's hover card to `02c-attachment-card.png`, then
clears them; sends "Summarize this
repository in three bullet points"; captures `03-running.png` after 1.5 s
and `04-finished.png` 1 s after `task/finished`; opens the model picker
(`modelPickerVisible = true`), captures `05-model-picker.png`, types into its
search field (`05-model-picker-search.png`), closes it; captures the home
screen in light, dark, narrow and compact with its menus (`05c-…`) and works
the effort slider with the keyboard and the mouse (`05d-…`; mouse drags here
and on the editor's panes are skipped when the app is in the background);
with `CTX_AUTOTEST_GIT=1` opens the strip's project and branch menus and
switches with them (`05e-…`, see `stripMenus`; needs a repository named
`colleague` beside the project);
switches to the Changes tab (`06-changes.png`), presses ⌘F there and
expects the diffs' find bar (`06b-changes-find.png`), with
`CTX_AUTOTEST_GIT=1` on a throwaway repository commits, discards and pushes for
real (`06c-*.png`; see `changesGit`; `06d-*.png` photographs the page's real
window, menus and dialogs, see `changesLook`; `06g-*.png` types, undoes and
commits beside the editor's change marks, see `changeMarks`), photographs the
Inspector's Run, Agents and Browser tabs in every state, light and dark, with
sample data (`11-*.png`, see `rightSidebar`), works the Agent | Editor switch,
the account menu and the smallest window (`12-*.png`, see `windowFrame`), and
the Project tab
(`07-project.png`); creates a worktree of the project (`worktree/create`,
expects it nested under the parent and selected), captures
`08-worktree.png`, then removes it with its branch (`worktree/remove`) and
expects the parent reselected; opens two files in the Editor and counts
their tree-sitter colours (`09-editor-rust.png`, `09b-editor-swift.png`),
presses ⌘F and expects the editor's find bar with the first line below it
(`09c-editor-find.png`), opens Find in Files with a query
(`09d-find-in-files.png`) and expects the first `files/grep` match to open
in the Editor with the match selected, opens files without a line and expects
them at the first column (`09h-editor-left-edge`), and hands the project's README to
`openExternal` as Finder would (`09e-open-file`); clicks the top bar's search field through
`NSWindow.sendEvent` and expects the palette to open (`click-search`); writes `result.json` (`{ok, steps: [...], transcriptItems,
error}`) into the directory and calls `NSApp.terminate` with exit 0 (1 on
failure). `CTX_AUTOTEST_ONLY=09c-editor-find,09d-find-in-files` runs the
setup steps and only the named ones. Screenshots use
`window.contentView.bitmapImageRepForCachingDisplay(in:)` + `cacheDisplay`
→ PNG (no screen-recording permission needed). Each step logs to stderr.

With `CTX_PERFBENCH=1` the script is shorter (window, backend, project, one
mock run) and ends with `PerfBench` (App/PerfBench.swift): it grows the chat
to each size in `CTX_PERFBENCH_STAGES` (default `0,10,30,60` synthetic runs,
replayed through `ChatState.apply`, half of them with three sub-agents) and at
each size measures a 9 s live run with four streaming sub-agents, 4 s of
composer typing, a scroller drag through the whole transcript and back, the
live run again (every row now built) and four Chat ⇄ Editor switches; at the
end one sub-agent with 150 tool calls opens in the Inspector's Agents tab
(checked to open at the bottom) and is dragged through. With
`CTX_PERFBENCH_VISUAL=1` every drag step also renders the scroll view and
counts the steps after which the content on screen moved by anything other
than the step (each synthetic run's text is unique so rows can be matched).
A probe
posts to the main queue every 8 ms and records the wait; `perf.json` has per
phase p50/p95/p99/max wait, `stalledMs` (wait beyond 16.7 ms) and process CPU.
Run it on a Release build, e.g. `CTX_PERFBENCH=1 CTX_DATA_DIR=<tmp>
"<app>/Contents/MacOS/Context" --mock --autotest <dir> --project <repo>`.

## Keyboard shortcuts (AppCommands.swift, the only owner)

| keys | action |
|---|---|
| ⌘N | New chat |
| ⌘O | Open project… · File → Open Recent submenu (+ Clear Menu) |
| ⌘K | Command palette (chats and actions first) |
| ⌘⇧F | Find in Files: the palette with matching code first |
| ⌘⇧M | Model picker |
| ⌘⇧I | Toggle the right pane (inspector; the chat in Editor mode) · ⌃⌘S the left one |
| ⌘4 | Editor mode · ⌘S save the selected document · ⌘⇧W close its tab |
| ⌘1 / ⌘2 / ⌘3 | Chat / Changes / Project tab |
| ⌘. | Cancel running task |
| ⌘⏎ | `primaryAction()` (approve the visible approval, else send) |
| ⌘⌫ | Deny the visible approval |
| ⌘⇧C | Copy transcript as Markdown · File → Export Chat as Markdown… |
| ⌘F | Find: the find bar of the focused file, diff or full output, of the Editor / Changes tab's text, else Find in chat |
| ⌘, | Settings (the profile page's last settings tab) |
| ⌘⇧R | Rebuild index |
| ⌘⌥Z | Undo Last Turn… (the keep-or-revert sheet for the newest message the user typed) |

Esc precedence: command palette → model picker / tools popover → clear the
composer selection. Esc never answers an approval.

## Persistence

- Recent projects: `~/Library/Application Support/ContextAgent/recent-projects.json`
  (`[{path, name, lastOpened, pinned}]`, max 30). Projects open at quit are
  reopened at launch.
- Preferences (UserDefaults): backend path override, appearance, context
  toggle per project, last selected project/session, sidebar/inspector
  visibility, last tab and last Changes file per project, recently used
  models per base URL (max 8), notification toggles, `autoInitGit`
  (Settings → General → Git, default on: `project/open` is sent with
  `init_git` so folders without a repository get one, and a toast says so; folders reopened at launch or after a backend restart pass `init_git: false`, so a remembered project whose repository went missing, such as a linked worktree whose `.git` file is gone, is not quietly turned into a new repository).
- Window frame via `setFrameAutosaveName("Main")`.
- API keys: Keychain only.

## Parallel sessions (worktrees)

The backend runs one task per project root, so a second prompt in a busy
project queues ("Waiting for “…”"). To start a task without waiting, the
project gets a linked git worktree (`worktree/create`, docs/desktop-protocol.md
"Worktrees"): a second checkout on its own `ctx/<name>` branch under
`~/.context-agent/worktrees/`, opened as a project of its own and nested
under the parent in the sidebar (`AppState.topLevelProjects` /
`worktrees(of:)`, matched by `ProjectInfo.git.worktree.parent_root`). Entry
points: File → New Chat in a Worktree (⌘⇧N), the project row's context menu,
the palette, and the composer's waiting hint ("Start in a new worktree
instead", ⌘⇧Return) which moves the draft to the new worktree's first chat
and sends it. A worktree row's × (or "Remove Worktree…") asks whether to
keep or delete the branch (`worktree/remove`, force: uncommitted changes in
the checkout are lost; refused while it runs). "Merge into <parent branch>…"
in the same menu lands the worktree's commits in the parent checkout
(`worktree/merge`: `git merge --no-ff` there, a merge commit; "Merge and
Remove Worktree" also takes the checkout and branch away), disabled while
either project runs; the backend refuses an uncommitted worktree and aborts
a conflicting merge, and the toast carries the reason. Afterwards the
parent's git status, commit log and project status are refreshed
(`AppState.mergeWorktree`). Closing the parent closes its
open worktrees too; the parent's context menu reopens them ("Open
Worktree"). Worktrees are remembered in `openProjectPaths` like any project
and never appear in Recents.

## Remote hosts (SSH)

Like Claude Code's and Codex's remote sessions, a project can live on
another machine: the app runs `ctx serve` there over SSH and talks the same
protocol through the SSH session's pipes (docs/desktop-protocol.md "Remote
hosts"). Nothing in the Swift code reaches the network itself; `ssh` is
the child process.

- **One connection per host.** `AppState.remotes[host.id]` is a
  `RemoteConnection` (App/RemoteHosts.swift): an `SSHHost` from
  `SSHHostStore` (Settings → Remote hosts, `ssh-hosts.json` next to the
  recents), its own `BackendClient` started with `BackendLaunch.ssh(host)`
  — `ssh -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=15 -T
  [-p port] [-i key] [-l user] <extras> -- <address> 'env PATH="$HOME/.local/bin:$HOME/.cargo/bin:…:$PATH" ctx serve'`
  (Backend/BackendLaunch.swift; `CTX_SSH_BINARY` replaces `/usr/bin/ssh`
  for tests) — a `state` (disconnected / connecting / ready / failed) and a
  `hint` (what ssh's last words mean: keys, PATH, the address, the host
  key). The local `AppState.backend` is unchanged; `--mock` applies to
  every backend. The connection is made when the first project on the host
  is opened (`AppState.connect`, concurrent callers share one attempt) and
  stays until Disconnect, Remove Host, or ssh exits: then
  `handleRemoteExit` fails the host's running chats, marks the connection
  failed and leaves the rows in place for Reconnect — never an automatic
  retry (a dropped VPN would spawn ssh every second).
- **Install ctx on host.** `remoteProblem(for:stderr:)` classifies a
  failure (`remoteHint` words it); `.ctxMissing` / `.ctxTooOld` set
  `RemoteConnection.needsCtx`, and a connection to a ctx older than the app
  is `isOutdated`. Either offers Install / Update ctx (the host editor after
  Test connection, the Settings row, the sidebar host menu), which is
  `AppState.installCtx(on:)` → `RemoteInstaller.install`
  (Backend/RemoteInstaller.swift): `uname -sm` over ssh, the release's
  `ctx-<target>.tar.gz` downloaded here, piped to `sh -c` on the host
  into `~/.local/bin`; then a saved host's ctx path is cleared and it
  reconnects. docs/remote-hosts.md "Installing ctx".
- **A remote project is a `ProjectState` with a `backend` and a `host`.**
  Every request about a project goes through `project.backend` (the
  `ProjectState` loads take no backend argument any more; AppState's
  per-project intents use `project.backend`, chat-scoped ones
  `backend(for: projectId)`), readiness is `AppState.isReady(project)`
  and the key check `needsAPIKey(for:)`, so a remote project never looks at
  the local backend's state. Notifications are routed by project id, which
  `openProject(path:host:)` keeps unique across backends (the same path on
  two hosts hashes to one `RepositoryId`: the second open is refused with a
  toast); `.log` lines get a `[host]` prefix, `.mcpStatus` is the local
  backend's only. `makeProject` builds the `ModelCatalog` from the host's
  `initialize` result.
- **Keys.** Preferences and recents key a project by `ProjectState.key` /
  `RecentProject.key`: the path locally, `ctx-ssh://<host uuid>/path` on a
  host (`RemoteProjectRef`). `openProjectPaths` mixes both; the local
  restore skips remote keys and `reopenRememberedRemoteProjects` (started
  by `startBackend`, once per launch) reconnects each host in parallel and
  reopens its folders. `openingProjectPaths` holds keys too (the loading
  rows decode them).
- **No shared filesystem.** The Files tab lists folders through `fs/list`
  (`FileTreeModel(root:remote:)`, async rows), the folder picker is the
  `RemoteFolderPicker` sheet over `fs/list {dirs_only}`, the Editor reads
  and writes through `file/read` / `file/write` as always but shows a
  placeholder for images and PDFs, Finder and "Open with Default Editor"
  actions are hidden (`FileRow.localActions`, `AppState.reveal`), and the
  Terminal tab's shells are `ssh -t <host> 'cd <root>; exec $SHELL -l'`
  (`TerminalWorkspace(directory:host:)`). Attachments: `task/run` and
  `task/steer` get the bytes (`RemoteAttachments.prepare` →
  `InlineImage` / `FileUpload.content`) instead of paths; the transcript
  keeps the local paths for its thumbnails, history shows names.
- **UI.** Welcome: "Open on a remote host…" under the open button (Settings
  → Remote hosts when none is configured). Sidebar: a "Remote" section
  listing every configured host (HostRow) with its projects, worktrees,
  opening rows and pinned recents beneath it; the local Projects section
  shows local projects only. File → Open Project on Remote Host… (⌘⇧O).
  Recents cards carry the host as a chip and open through
  `AppState.openRecent`. The Inspector Run tab's backend section follows the
  selected project's host connection (Reconnect instead of Retry).

## Build and run

```
xcodebuild -project apps/macos/ContextAgent.xcodeproj -scheme ContextAgent -configuration Debug build
```

The project (`objectVersion = 77`, one `PBXFileSystemSynchronizedRootGroup`,
no `PBXBuildFile` entries, `GENERATE_INFOPLIST_FILE = YES`,
`ENABLE_APP_SANDBOX = NO`, `ENABLE_USER_SCRIPT_SANDBOXING = NO`, ad-hoc
signing `-`, `ENABLE_HARDENED_RUNTIME = NO`, bundle id
`dev.contextagent.desktop`, product "Context", category developer-tools)
was validated on Xcode 26.6. The hardened runtime is off for these ad-hoc
builds because its library validation refuses the embedded Sparkle.framework
when nothing carries a Team ID (dyld: "different Team IDs");
`scripts/release.sh` turns it on (`--options runtime`) when it re-signs
everything with the Developer ID. xcodebuild
auto-creates the scheme. The "Embed ctx backend" Run Script phase declares
`$(CODESIGNING_FOLDER_PATH)/Contents/Helpers/ctx` as its output (so CodeSign
re-runs) and runs `scripts/embed-ctx.sh`: `cargo build --release -p ctx-cli`
when cargo is available (`CTX_SKIP_CARGO=1` reuses `target/release/ctx`),
copies the binary into `Contents/Helpers/ctx` and ad-hoc signs it; a missing
binary only prints a warning. Acceptance: `codesign --verify --deep --strict`
on the built app passes; the app launches; `ctx serve --mock` answers
`initialize` from inside the bundle.

### Updates

Releases update themselves with [Sparkle](https://sparkle-project.org)
(`App/Updater.swift`). An update replaces the whole bundle, so the app and
`Contents/Helpers/ctx` always move together and the backend never runs
against an app speaking another protocol version. `apps/macos/Info.plist`
(merged with the generated one) holds the feed, the EdDSA public key and the
defaults: check daily, download in the background, install on quit, verify
the signature before unpacking. The feed is
`https://github.com/Model-Gateway/context-agent/releases/latest/download/appcast.xml`:
`scripts/release.sh` sets `CFBundleVersion` to the release version (what
Sparkle compares), re-signs Sparkle's helpers with the Developer ID, writes
`dist/appcast.xml` with the zip's EdDSA signature (`NOTES=<file.md>` embeds
Markdown release notes) and, with `PUBLISH=1`, creates the GitHub release
with the zip, dmg and appcast. Only Developer ID builds start the updater:
Xcode and local `xcodebuild` builds (ad hoc) and `--autotest` runs show the
version without update controls. "Install and Relaunch" while a task runs
asks whether to restart now (stopping it) or once every task has finished.
`CTX_UPDATE_FEED=<url>` points a release build at another appcast.
