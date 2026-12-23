import SwiftUI

/// Every icon used in the app, in one place: Lucide's, drawn as custom
/// symbols by `scripts/icons/icons.mjs` into the asset catalog's `Icons`
/// folder. Show one with `Image(icon:)`; `.font(.system(size:))` sizes it,
/// and the weight is always the same.
enum Icons {
    static let welcome = "hand"
    static let newChat = "plus"
    static let projects = "folder-plus"
    static let changes = "git-branch"
    static let project = "box"
    static let inspector = "panel-right"
    static let settings = "settings"
    static let search = "search"
    static let filter = "list-filter"
    static let send = "arrow-up"
    static let stop = "stop"
    static let queued = "clock"
    static let attach = "plus"
    static let model = "asterisk"
    static let copy = "copy"
    static let check = "circle-check"
    static let failed = "circle-x"
    static let stopped = "circle-stop"
    static let approval = "hand"
    static let permissionAuto = "zap"
    static let permissionBypass = "shield-alert"
    static let effort = "gauge-50"
    /// Sub-agents (the Ultra effort tier).
    static let agents = "bot"
    static let agentExplore = "search"
    static let agentImplement = "hammer"
    static let validationPass = "badge-check"
    static let validationFail = "badge-x"
    static let chevronDown = "chevron-down"
    static let chevronRight = "chevron-right"
    static let folder = "folder"
    static let branch = "git-branch"
    static let pin = "pin"
    static let close = "x"
    static let refresh = "rotate-cw"
    static let warning = "triangle-alert"
    static let info = "info"
    static let thinking = "brain"
    static let file = "file-text"
    static let editor = "code-xml"
    static let save = "download"
    static let terminal = "terminal"
    /// The Inspector Browser tab and the `browser` tool.
    static let browser = "globe"
    static let mcp = "puzzle"
    static let apps = "layout-grid"
    static let run = "play"
    static let memory = "brain-circuit"
    static let context = "scan-search"
    static let prompt = "file-text"

    // Used by the shared components.
    static let copied = "check"
    static let clear = "circle-x-fill"
    static let openFull = "external-link"

    // Names the views used to write inline.
    static let chat = "message-circle"
    static let pinned = "pin-fill"
    static let key = "key"
    static let doctor = "stethoscope"
    static let chart = "chart-no-axes-column"
    static let trash = "trash"
    static let follow = "arrow-down-to-line"
    static let chevronUp = "chevron-up"
    static let arrowDown = "arrow-down"
    static let addCustom = "circle-plus"
    static let fix = "wrench"
    static let refactor = "refresh-cw"
    static let pricing = "circle-dollar-sign"
    static let byok = "key"
    static let spending = "gauge-33"
    static let billing = "credit-card"
    static let appearance = "contrast"
    static let radioOn = "radio-on"
    static let radioOff = "circle"
    static let externalLink = "arrow-up-right"
    static let edit = "pencil"
    static let undo = "undo-2"
    static let reveal = "folder-open"
    static let merge = "git-merge"
    static let newFile = "file-plus"
    static let more = "ellipsis"
    // Changes tab git actions
    static let stage = "plus"
    static let unstage = "minus"
    static let discard = "undo-2"
    static let commit = "circle-check"
    static let commitDot = "git-commit-horizontal"
    static let push = "arrow-up"
    static let pull = "arrow-down"
    static let fetch = "refresh-cw"
    static let generate = "sparkle"
    static let commits = "rotate-ccw-clock"
    static let newBranch = "git-branch-plus"
    // Account (ModelGateway)
    static let account = "circle-user"
    static let signIn = "user-key"
    static let signOut = "log-out"
    static let gateway = "globe"
    static let usage = "grid-3x3"
    static let plan = "credit-card"
    static let contextCredit = "gift"
    static let invite = "users"
    static let worktree = "git-fork"
    /// A machine reached over SSH (Settings → Remote hosts, the sidebar).
    static let remoteHost = "server"
    static let remoteProject = "hard-drive"

    /// The glyph of a `suggest/starters` kind (empty chat suggestions).
    static func starter(_ kind: String) -> String {
        switch kind {
        case "fix": return "bug"
        case "explain": return context
        case "refactor": return refactor
        case "test": return check
        case "docs": return file
        case "review": return "eye"
        case "feature": return generate
        case "cleanup": return "scissors"
        default: return "message-square-text"
        }
    }

    /// The file-type glyph for a path, by extension.
    static func fileType(_ path: String) -> String {
        switch (path as NSString).pathExtension.lowercased() {
        case "json", "jsonc":
            return "file-braces"
        case "toml", "yaml", "yml", "ini", "cfg", "conf", "plist", "env", "lock":
            return "file-cog"
        case "sh", "bash", "zsh", "fish", "ps1":
            return "file-terminal"
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "avif", "ico", "bmp", "tiff":
            return "file-picture"
        case "csv", "tsv", "xlsx":
            return "file-spreadsheet"
        case "sql", "db", "sqlite":
            return "database"
        case "html", "htm", "xhtml", "xml", "svg", "vue", "svelte", "jsx", "tsx", "astro",
             "css", "scss", "sass", "less", "swift",
             "rs", "py", "js", "mjs", "cjs", "ts", "go", "c", "h", "cc", "cpp", "hpp", "m", "mm",
             "java", "kt", "kts", "rb", "php", "cs", "scala", "lua", "dart", "zig", "ex", "exs", "hs":
            return "file-code"
        default:
            return file
        }
    }

    /// The icon of an app in the catalog, which names SF Symbols.
    static func app(_ symbol: String) -> String {
        switch symbol {
        case "macwindow.and.cursorarrow": return "square-mouse-pointer"
        case "books.vertical": return "library-big"
        case "arrow.down.doc": return "file-down"
        case "theatermasks": return "drama"
        case "list.number": return "list-ordered"
        case "brain": return thinking
        case "checklist": return "list-checks"
        case "chevron.left.forwardslash.chevron.right": return editor
        case "cylinder.split.1x2": return "database"
        case "exclamationmark.triangle": return warning
        case "magnifyingglass": return search
        case "paintbrush.pointed": return "paintbrush"
        case "wrench.and.screwdriver": return fix
        default: return mcp
        }
    }

    /// The Context mark, 22 pt `textPrimary` by default.
    struct LogoView: View {
        var size: CGFloat

        init(size: CGFloat = 22) {
            self.size = size
        }

        var body: some View {
            LogoShape()
                .fill(Theme.textPrimary)
                .frame(width: size, height: size)
                .accessibilityElement()
                .accessibilityLabel("Context")
        }
    }

    /// The mark's five facets: two tall arms and two lower wedges around an
    /// open hexagonal core. Traced on an 885-unit square; the right half
    /// mirrors the left about x = 442.5.
    struct LogoShape: Shape {
        private static let unit: CGFloat = 885
        private static let arm: [CGPoint] = [
            CGPoint(x: 420, y: 0), CGPoint(x: 261, y: 116), CGPoint(x: 261, y: 388.5),
            CGPoint(x: 34.5, y: 528), CGPoint(x: 8.5, y: 744.5), CGPoint(x: 330, y: 546.5),
            CGPoint(x: 331.5, y: 459), CGPoint(x: 420, y: 395),
        ]
        private static let wedge: [CGPoint] = [
            CGPoint(x: 420, y: 640), CGPoint(x: 348, y: 593), CGPoint(x: 34.5, y: 790),
            CGPoint(x: 241.5, y: 885), CGPoint(x: 420, y: 771.5),
        ]

        func path(in rect: CGRect) -> Path {
            let side = min(rect.width, rect.height)
            let scale = side / Self.unit
            let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
            var path = Path()
            for polygon in [Self.arm, Self.wedge] {
                for mirrored in [false, true] {
                    let points = polygon.map { point in
                        CGPoint(
                            x: origin.x + (mirrored ? Self.unit - point.x : point.x) * scale,
                            y: origin.y + point.y * scale
                        )
                    }
                    path.addLines(points)
                    path.closeSubpath()
                }
            }
            return path
        }
    }
}

extension Image {
    /// One of `Icons`. VoiceOver skips it: the control or the text beside it
    /// carries the label.
    init(icon: String) {
        self.init(decorative: icon)
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: String, icon: String) {
        self.init { Text(title) } icon: { Image(icon: icon) }
    }
}

#Preview("Icons") {
    let names: [String] = [
        Icons.welcome, Icons.newChat, Icons.projects, Icons.changes, Icons.project, Icons.inspector,
        Icons.settings, Icons.search, Icons.send, Icons.stop, Icons.queued, Icons.copy, Icons.check,
        Icons.failed, Icons.stopped, Icons.approval, Icons.validationPass, Icons.validationFail, Icons.chevronDown,
        Icons.chevronRight, Icons.folder, Icons.pin, Icons.close, Icons.refresh, Icons.warning, Icons.info,
        Icons.thinking, Icons.file, Icons.terminal, Icons.memory, Icons.context,
    ]
    return VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
            Icons.LogoView()
            Icons.LogoView(size: 32)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(28)), count: 12), spacing: 8) {
            ForEach(names, id: \.self) { name in
                Image(icon: name).font(.system(size: 16)).foregroundStyle(Theme.textSecondary)
            }
        }
    }
    .padding(24)
    .background(Theme.canvas)
}
