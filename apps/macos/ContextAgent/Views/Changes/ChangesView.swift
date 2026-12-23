import SwiftUI
import AppKit

/// The Changes tab: check the files, write a message, commit. The list on
/// the left ticks files in and out of the commit (git's index) with the
/// commit box under it; the page on the right shows every file's diff as a
/// card (`DiffPage`) under the branch bar. Actions live in GitActions.swift;
/// AppState refreshes the status on `file_changed` / `task/finished`.
struct ChangesView: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        Group {
            if let project = appState.selectedProject {
                ChangesContent(project: project)
                    .id(project.id)
            } else {
                EmptyPlaceholder(
                    systemImage: Icons.changes,
                    title: "No project open",
                    subtitle: "Open a project to review and commit its changes.",
                    actionTitle: "Open a project…"
                ) {
                    Task { await appState.chooseProject() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.canvas)
    }
}

// MARK: - Content

/// What a discard confirmation covers.
private struct DiscardTarget: Identifiable {
    let id = UUID()
    var files: [GitFileStatus]
    var staged: Bool
}

/// The windows and confirmations both panes open.
@Observable
private final class ChangesDialogs {
    var push = false
    var newBranch = false
    var commitFile: GitFileStatus?
    var discard: DiscardTarget?
    var undoCommit = false
}

private struct ChangesContent: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState

    @State private var dialogs = ChangesDialogs()
    @State private var paneWidth: CGFloat = 0

    var body: some View {
        Group {
            if !project.isGitRepository {
                EmptyPlaceholder(
                    systemImage: Icons.changes,
                    title: "Not a git repository",
                    subtitle: "Changes shows what is different since your last commit, so it needs a project that uses git."
                )
            } else if let status = project.gitStatus {
                split(status)
            } else if let error = project.gitError {
                EmptyPlaceholder(
                    systemImage: Icons.warning,
                    title: "Couldn’t read the changes",
                    subtitle: error,
                    actionTitle: "Retry"
                ) {
                    Task { await appState.refreshGit(project: project) }
                }
            } else {
                LoadingNote(text: "Reading changes…")
            }
        }
        .onAppear { project.changesVisible = true }
        .onDisappear { project.changesVisible = false }
        .task { await load() }
        // The agent or a terminal committed, fetched or switched branches.
        .task(id: [project.gitStatus?.branch, project.gitStatus?.head, project.gitStatus?.upstream, "\(project.gitStatus?.ahead ?? 0)"]) {
            await appState.loadCommitLog(project)
        }
    }

    private func load() async {
        // Before the status, which may be there already; `refreshGit` loads the diffs.
        project.changesVisible = true
        if let path = project.selectedChangePath, project.changeScroll == nil {
            appState.selectChange(path: path, in: project)
        }
        await appState.refreshGit(project: project)
        await appState.loadBranches(project)
    }

    /// The list is 320 pt when the pane has room and narrows to 256 pt with
    /// both sidebars open in a small window.
    private var listWidth: CGFloat {
        guard paneWidth > 0 else { return 320 }
        return min(320, max(256, (paneWidth * 0.4).rounded()))
    }

    private func split(_ status: GitStatus) -> some View {
        HStack(spacing: 0) {
            ChangeListPane(project: project, status: status, dialogs: dialogs)
                .frame(width: listWidth)
                .frame(maxHeight: .infinity)
                .hairline(.trailing)
            VStack(spacing: 0) {
                BranchBar(project: project, status: status, dialogs: dialogs)
                diffs(status)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.surfaceSunken)
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { paneWidth = $0 }
        .changesDialogs(dialogs, project: project, status: status)
    }

    @ViewBuilder
    private func diffs(_ status: GitStatus) -> some View {
        if status.files.isEmpty {
            CleanPage(project: project, status: status, dialogs: dialogs)
        } else if let cards = project.changeCards, !cards.isEmpty {
            DiffPage(cards: cards, scrollRequest: project.changeScroll) { card in
                Task { await project.showChangeCard(card) }
            } header: { card, collapsed, toggle in
                CardHeader(project: project, card: card, isCollapsed: collapsed, dialogs: dialogs, toggle: toggle)
                    .environment(appState)
            }
        } else if let error = project.changeCardsError {
            EmptyPlaceholder(systemImage: Icons.warning, title: "Couldn’t load the changes", subtitle: error, actionTitle: "Retry") {
                Task { await project.loadChangeCards() }
            }
        } else {
            LoadingNote(text: "Loading changes…")
        }
    }
}

/// The list without the diffs, for the editor's left pane: a click opens the
/// file in the editor beside it.
struct ChangesSidePane: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState

    @State private var dialogs = ChangesDialogs()

    var body: some View {
        Group {
            if !project.isGitRepository {
                EmptyPlaceholder(systemImage: Icons.changes, title: "Not a git repository", subtitle: "Changes needs a project that uses git.")
            } else if let status = project.gitStatus {
                ChangeListPane(project: project, status: status, dialogs: dialogs, isBesideEditor: true)
                    .changesDialogs(dialogs, project: project, status: status)
            } else if let error = project.gitError {
                EmptyPlaceholder(systemImage: Icons.warning, title: "Couldn’t read the changes", subtitle: error, actionTitle: "Retry") {
                    Task { await appState.refreshGit(project: project) }
                }
            } else {
                LoadingNote(text: "Reading changes…")
            }
        }
        .task { await appState.refreshGit(project: project) }
        .task(id: [project.gitStatus?.branch, project.gitStatus?.head, project.gitStatus?.upstream, "\(project.gitStatus?.ahead ?? 0)"]) {
            await appState.loadCommitLog(project)
        }
    }
}

/// The sheets and confirmations the list and the page open.
private struct ChangesDialogsModifier: ViewModifier {
    @Environment(AppState.self) private var appState
    @Bindable var dialogs: ChangesDialogs
    let project: ProjectState
    let status: GitStatus

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $dialogs.push) {
                PushSheet(project: project).environment(appState)
            }
            .sheet(isPresented: $dialogs.newBranch) {
                NewBranchSheet(project: project).environment(appState)
            }
            .sheet(item: $dialogs.commitFile) { file in
                CommitFileSheet(project: project, file: file).environment(appState)
            }
            .confirm($dialogs.discard) { target in
                ConfirmDialog(title: discardTitle(target), message: discardMessage(target), buttons: [
                    DialogButton("Discard changes", isDestructive: true) {
                        Task { await appState.discard(target.files, staged: target.staged, in: project) }
                    },
                ])
            }
            .confirm("Undo the last commit?", isPresented: $dialogs.undoCommit, message: undoMessage(status), buttons: [
                DialogButton("Undo commit") { Task { await appState.undoLastCommit(in: project) } },
            ])
    }

    private func discardTitle(_ target: DiscardTarget) -> String {
        if target.files.count == 1 { return "Discard your changes to \((target.files[0].path as NSString).lastPathComponent)?" }
        return "Discard your changes to \(target.files.count) files?"
    }

    private func discardMessage(_ target: DiscardTarget) -> String {
        // `A` is new too, unless only what was edited after ticking it goes.
        let new = target.files.filter { $0.code == "?" || (target.staged && $0.code == "A") }.count
        let kept = !target.staged && target.files.contains(where: \.inIndex)
        let total = target.files.count
        let back = kept ? "the version that is ready to commit" : "your last commit"
        var parts: [String] = []
        if new == total {
            parts.append(total == 1 ? "It is a new file, so it will be deleted." : "They are new files, so they will be deleted.")
        } else {
            parts.append(total == 1 ? "The file goes back to \(back)." : "The files go back to \(back).")
            if new > 0 { parts.append("\(new) new file\(new == 1 ? " is" : "s are") deleted.") }
        }
        parts.append("You can’t undo this.")
        return parts.joined(separator: " ")
    }

    private func undoMessage(_ status: GitStatus) -> String {
        let subject = ChatState.clip(status.headSubject ?? "", 60)
        let pushed = status.upstream != nil && (status.ahead ?? 0) == 0
        return "“\(subject)” is removed from \(status.branch ?? "the branch"). Its changes stay, ready to commit again."
            + (pushed ? " It is already on \(status.upstream ?? "the remote") and stays there." : "")
    }
}

private extension View {
    func changesDialogs(_ dialogs: ChangesDialogs, project: ProjectState, status: GitStatus) -> some View {
        modifier(ChangesDialogsModifier(dialogs: dialogs, project: project, status: status))
    }
}

private struct LoadingNote: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            BrailleSpinner(size: 16)
            Text(text)
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - File list

/// Header, "Ready to commit", "Not included", recent commits, and the
/// commit box at the bottom.
private struct ChangeListPane: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let status: GitStatus
    let dialogs: ChangesDialogs
    /// In the editor's narrow left pane: files open in the editor, and the
    /// header leads to the full page.
    var isBesideEditor = false

    @FocusState private var listFocused: Bool

    private var ready: [GitFileStatus] { status.stagedFiles }
    private var left: [GitFileStatus] { status.unstagedFiles }
    private var rows: [(file: GitFileStatus, staged: Bool)] {
        ready.map { ($0, true) } + left.map { ($0, false) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let error = project.gitError { errorBanner(error) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 14) {
                        if !ready.isEmpty {
                            group(ready, staged: true, title: isBesideEditor ? "Ready" : "Ready to commit") {
                                textButton("Leave out all") { appState.setIncluded(false, files: ready, in: project) }
                            }
                            // On the shape alone: on the group it would blur under every word.
                            .background {
                                RoundedRectangle(cornerRadius: Theme.Metrics.radius, style: .continuous)
                                    .fill(Theme.surface)
                                    .shadow(color: .black.opacity(0.04), radius: 1, y: 1)
                                    .shadow(color: .black.opacity(0.03), radius: 5, y: 3)
                            }
                            .overlay(RoundedRectangle(cornerRadius: Theme.Metrics.radius, style: .continuous).strokeBorder(Theme.border, lineWidth: 1))
                        }
                        if !left.isEmpty {
                            group(left, staged: false, title: "Not included") {
                                textButton("Include all") { appState.setIncluded(true, files: left, in: project) }
                                notIncludedMenu
                            }
                        }
                        if !project.commitLog.isEmpty { commits }
                    }
                    .padding(.horizontal, isBesideEditor ? 6 : 12)
                    .padding(.top, 2)
                    .padding(.bottom, 12)
                }
                .focusable()
                .focused($listFocused)
                .focusEffectDisabled()
                .onMoveCommand { move($0, proxy: proxy) }
                .onKeyPress(.space) {
                    guard let row = rows.first(where: isSelected) else { return .ignored }
                    toggle(row.file, staged: row.staged)
                    return .handled
                }
                .onKeyPress(.return) {
                    guard isBesideEditor, let row = rows.first(where: isSelected) else { return .ignored }
                    open(row.file)
                    return .handled
                }
            }
            if !status.files.isEmpty {
                CommitBox(project: project, status: status, dialogs: dialogs)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changed files")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Changes")
                .font(isBesideEditor ? .app(size: 13, weight: .medium) : .app(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize()
            // The rail's badge counts them beside the editor.
            if !isBesideEditor || status.files.isEmpty {
                Text(status.files.isEmpty ? "No changes" : "\(status.files.count) file\(status.files.count == 1 ? "" : "s")")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            if let busy = project.gitBusy {
                BrailleSpinner(size: 11, tint: Theme.textSecondary)
                    .help(busy)
                    .accessibilityLabel(busy)
            }
            Spacer(minLength: 4)
            if !status.files.isEmpty {
                LineCounts(added: project.lineChanges.added, removed: project.lineChanges.removed)
            }
            if isBesideEditor {
                IconButton(Icons.externalLink, label: "Open the Changes page", size: 11.5) { appState.sidebarItem = .changes }
            }
        }
        .padding(.leading, isBesideEditor ? 14 : 18)
        .padding(.trailing, isBesideEditor ? 5 : 16)
        .frame(height: isBesideEditor ? 38 : 52)
    }

    private func group<Actions: View>(_ files: [GitFileStatus], staged: Bool, title: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 2) {
            heading(title, count: files.count, actions: actions)
            ForEach(files) { file in
                ChangeRow(
                    file: file,
                    staged: staged,
                    card: project.changeCards?.first { $0.path == file.path && $0.staged == staged },
                    isIncluded: project.pendingInclude[ChangeCard.id(path: file.path, staged: staged)] ?? staged,
                    isSelected: isSelected((file, staged)),
                    toggle: { toggle(file, staged: staged) },
                    select: {
                        listFocused = true
                        appState.selectChange(path: file.path, staged: staged, in: project)
                        if isBesideEditor { open(file) }
                    },
                    discard: staged || file.isConflicted ? nil : { dialogs.discard = DiscardTarget(files: [file], staged: false) }
                )
                .rightClickMenu { fileMenu(file, staged: staged, project: project, dialogs: dialogs, appState: appState) }
                .id(ChangeCard.id(path: file.path, staged: staged))
            }
        }
        .padding(4)
    }

    private func heading<Actions: View>(_ title: String, count: Int?, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.app(size: 12, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            if let count {
                Text(verbatim: "\(count)")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
            }
            Spacer(minLength: 2)
            actions()
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Theme.Font.caption)
            .foregroundStyle(Theme.textSecondary)
            .fixedSize()
    }

    private var notIncludedMenu: some View {
        let discardable = left.filter { !$0.isConflicted }
        return MoreMenu(label: "More for files that are not included") {
            MenuEntry("Include all", icon: Icons.stage) { appState.setIncluded(true, files: left, in: project) }
            MenuEntry.divider
            MenuEntry("Discard all…", icon: Icons.discard, isDestructive: true) {
                dialogs.discard = DiscardTarget(files: discardable, staged: false)
            }
            .disabled(discardable.isEmpty || project.gitBusy != nil)
        }
    }

    private var commits: some View {
        VStack(spacing: 2) {
            heading("Recent commits", count: nil) {}
            ForEach(Array(project.commitLog.prefix(8).enumerated()), id: \.element.id) { index, entry in
                CommitRow(
                    entry: entry,
                    age: CommitRow.age(entry.date),
                    isUnpushed: project.unpushedCommits.contains { $0.hash == entry.hash },
                    undo: index == 0 && project.commitLog.count > 1 ? { dialogs.undoCommit = true } : nil
                )
            }
        }
        .padding(4)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(icon: Icons.warning)
                .font(.system(size: 11, weight: .medium))
            Text(error)
                .font(Theme.Font.caption)
                .lineLimit(3)
            Spacer(minLength: 0)
            Button("Retry") { Task { await appState.refreshGit(project: project) } }
                .buttonStyle(.plain)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.accent)
        }
        .foregroundStyle(Theme.danger)
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Theme.danger.opacity(0.08))
    }

    /// A deleted file, or a new folder listed as one entry, has only its page.
    private func open(_ file: GitFileStatus) {
        let hasText = file.code != "D" && !file.path.hasSuffix("/")
        appState.reveal(path: file.path, in: project, action: hasText ? .openInEditor : .showInChanges)
    }

    private func isSelected(_ row: (file: GitFileStatus, staged: Bool)) -> Bool {
        row.file.path == project.selectedChangePath && row.staged == project.selectedChangeStaged
    }

    private func toggle(_ file: GitFileStatus, staged: Bool) {
        let id = ChangeCard.id(path: file.path, staged: staged)
        appState.setIncluded(!(project.pendingInclude[id] ?? staged), files: [file], from: staged, in: project)
    }

    private func move(_ direction: MoveCommandDirection, proxy: ScrollViewProxy) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex(where: isSelected)
        let next: Int
        switch direction {
        case .down: next = current.map { min($0 + 1, rows.count - 1) } ?? 0
        case .up: next = current.map { max($0 - 1, 0) } ?? 0
        default: return
        }
        guard next != current else { return }
        let target = rows[next]
        withAnimation(.easeOut(duration: 0.12)) { proxy.scrollTo(ChangeCard.id(path: target.file.path, staged: target.staged), anchor: nil) }
        appState.selectChange(path: target.file.path, staged: target.staged, in: project)
    }
}

/// Checkbox, name and counts over "● Edited  services/api".
private struct ChangeRow: View {
    let file: GitFileStatus
    let staged: Bool
    let card: ChangeCard?
    let isIncluded: Bool
    let isSelected: Bool
    let toggle: () -> Void
    let select: () -> Void
    /// Shown instead of the counts while hovered.
    let discard: (() -> Void)?

    @State private var hovering = false

    private var code: String { file.code(staged: staged) }
    /// The second row of a file that was edited again after it was ticked.
    private var status: String { !staged && file.inIndex && !file.isConflicted ? "More edits" : ChangesStatus.label(for: code) }
    private var added: Int? { card?.additions ?? file.insertions }
    private var removed: Int? { card?.deletions ?? file.deletions }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            CheckBox(isOn: isIncluded, label: "Include \(file.path)", action: toggle)
                .padding(.top, 1)
            Button(action: select) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: (file.path as NSString).lastPathComponent)
                            .font(.app(size: 13, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if hovering, discard != nil {
                            Color.clear.frame(width: 20, height: 16)
                        } else {
                            LineCounts(added: added, removed: removed, weight: .regular)
                        }
                    }
                    HStack(spacing: 5) {
                        Circle()
                            .fill(ChangesStatus.tint(for: code))
                            .frame(width: 6, height: 6)
                        Text(status)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize()
                        Text(verbatim: directory)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .padding(.leading, 1)
                    }
                    .font(Theme.Font.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(file.path), \(status), \(LineCounts.spoken(added: added, removed: removed))")
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        }
        .overlay(alignment: .topTrailing) {
            if hovering, let discard {
                IconButton(Icons.discard, label: "Discard changes…", size: 11, action: discard)
                    .offset(x: 4, y: -3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        // Everything the highlight covers selects the file: the padding and
        // the gap beside the checkbox too. The buttons on top go first.
        .background {
            Button(action: select) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected || hovering ? Theme.surfaceRaised : Color.clear)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityHidden(true)
        }
        .onHover { hovering = $0 }
    }

    private var directory: String {
        let directory = (file.path as NSString).deletingLastPathComponent
        return directory == "." ? "" : directory
    }
}

/// A recent commit: its subject and age, or "Not pushed".
private struct CommitRow: View {
    @Environment(AppState.self) private var appState
    let entry: GitLogEntry
    /// From the list, so that every refresh brings it up to date.
    let age: String
    let isUnpushed: Bool
    /// The latest commit only.
    let undo: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: entry.subject)
                .font(Theme.Font.secondary)
                .foregroundStyle(isUnpushed ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            Text(isUnpushed ? "Not pushed" : age)
                .font(Theme.Font.caption)
                .foregroundStyle(isUnpushed ? Theme.accent : Theme.textTertiary)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .hoverHighlight()
        .help("\(entry.short) · \(entry.author)\n\(entry.subject)")
        .rightClickMenu {
            MenuEntry("Copy hash", icon: Icons.copy) { appState.copyToPasteboard(entry.hash) }
            MenuEntry("Copy message", icon: Icons.file) { appState.copyToPasteboard(entry.subject) }
            if let undo {
                MenuEntry.divider
                MenuEntry("Undo commit…", icon: Icons.undo, action: undo)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "now", "5m", "2h", "3d", "6w", "2y".
    static func age(_ iso: String, now: Date = Date()) -> String {
        guard let date = try? Date(iso, strategy: .iso8601) else { return "" }
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        switch minutes {
        case ..<1: return "now"
        case ..<60: return "\(minutes)m"
        case ..<1440: return "\(minutes / 60)h"
        case ..<20160: return "\(minutes / 1440)d"
        case ..<525_600: return "\(minutes / 10080)w"
        default: return "\(minutes / 525_600)y"
        }
    }
}

// MARK: - Menus

/// "…" with a menu.
private struct MoreMenu: View {
    let label: String
    @MenuBuilder let entries: @MainActor () -> [MenuEntry]
    @State private var hovering = false

    var body: some View {
        MenuButton(alignment: .trailing, entries: entries) {
            Image(icon: Icons.more)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .fixedSize()
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A file's actions: "…" on its card, right click in the list.
@MainActor
@MenuBuilder
private func fileMenu(_ file: GitFileStatus, staged: Bool, project: ProjectState, dialogs: ChangesDialogs, appState: AppState) -> [MenuEntry] {
    let isOff = file.isConflicted || project.gitBusy != nil
    let open = { (action: PathAction) in appState.reveal(path: file.path, in: project, action: action) }
    if staged {
        MenuEntry("Leave out", icon: Icons.unstage) { appState.setIncluded(false, files: [file], in: project) }
    } else {
        MenuEntry("Include", icon: Icons.stage) { appState.setIncluded(true, files: [file], in: project) }
    }
    MenuEntry("Commit only this file…", icon: Icons.commitDot) { dialogs.commitFile = file }.disabled(isOff)
    MenuEntry.divider
    MenuEntry("Open in Editor", icon: Icons.editor) { open(.openInEditor) }
    MenuEntry("Open in default app", icon: Icons.openFull) { open(.openWithEditor) }
    MenuEntry("Reveal in Finder", icon: Icons.reveal) { open(.revealInFinder) }
    MenuEntry("Copy path", icon: Icons.copy) { open(.copyPath) }
    MenuEntry.divider
    MenuEntry("Discard changes…", icon: Icons.discard, isDestructive: true) {
        dialogs.discard = DiscardTarget(files: [file], staged: staged)
    }.disabled(isOff)
}

// MARK: - Commit box

private struct CommitBox: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let status: GitStatus
    let dialogs: ChangesDialogs

    @FocusState private var focused: Bool
    @State private var buttonWidth: CGFloat = 295

    private var ticked: Int { status.stagedFiles.count }
    private var total: Int { status.files.count }
    private var isMessageEmpty: Bool { project.commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var canCommit: Bool { !isMessageEmpty && project.gitBusy == nil }

    private func files(_ count: Int) -> String { "\(count) file\(count == 1 ? "" : "s")" }

    /// With nothing ticked the button takes everything, and says so.
    private var commitCount: String {
        "Commit " + (ticked > 0 ? files(ticked) : (total == 1 ? "1 file" : "all \(total) files"))
    }
    private var commitTitle: String { commitCount + (status.branch.map { " to \($0)" } ?? "") }

    var body: some View {
        VStack(spacing: 10) {
            message
            commitButton
        }
        .padding(12)
        .hairline(.top)
        .onChange(of: focused) { project.commitBoxFocused = focused }
        .onDisappear { project.commitBoxFocused = false }
        .onAppear {
            guard project.wantsCommitFocus else { return }
            project.wantsCommitFocus = false
            focused = true
        }
    }

    private var message: some View {
        @Bindable var project = project
        return VStack(alignment: .leading, spacing: 8) {
            // The hidden text sizes the editor: one line, growing to about six.
            Text(project.commitMessage.isEmpty ? " " : project.commitMessage + (project.commitMessage.hasSuffix("\n") ? " " : ""))
                .font(Theme.Font.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: 18, maxHeight: 108, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .hidden()
                .overlay {
                    TextEditor(text: $project.commitMessage)
                        .font(Theme.Font.secondary)
                        .foregroundStyle(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .focused($focused)
                        // The editor's own inset.
                        .padding(.horizontal, -5)
                        .accessibilityLabel("Commit message")
                }
                .overlay(alignment: .topLeading) {
                    if project.commitMessage.isEmpty {
                        Text("Describe your changes")
                            .font(Theme.Font.secondary)
                            .foregroundStyle(Theme.textTertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            Button {
                Task { await appState.generateCommitMessage(in: project) }
            } label: {
                HStack(spacing: 6) {
                    if project.generatingMessage {
                        BrailleSpinner(size: 11, tint: Theme.textSecondary)
                    } else {
                        Image(icon: Icons.generate)
                    }
                    Text(project.generatingMessage ? "Writing…" : "Write it for me")
                }
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(project.generatingMessage)
            .help(ticked > 0 ? "Describe the ticked files with the project’s model" : "Describe the changes with the project’s model")
        }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Metrics.radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.radius, style: .continuous)
                .strokeBorder(focused ? Theme.accent : Theme.borderStrong, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    private var commitButton: some View {
        HStack(spacing: 0) {
            Button {
                Task { await appState.commitFromBox(in: project) }
            } label: {
                // Without the branch where a long name leaves no room.
                ViewThatFits(in: .horizontal) {
                    Text(commitTitle).fixedSize()
                    Text(commitCount).lineLimit(1)
                }
                    .padding(.leading, 34)
                    .padding(.trailing, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(BareButtonStyle())
            .disabled(!canCommit)
            .help(canCommit ? "\(commitTitle) (⌘⏎)" : "Describe your changes first")
            MenuButton(alignment: .trailing, above: true, width: buttonWidth) {
                if ticked > 0 {
                    MenuEntry("Commit \(files(ticked))", icon: Icons.commitDot, hint: "⌘⏎") { Task { await appState.commitFromBox(in: project) } }
                        .disabled(isMessageEmpty)
                }
                if ticked == 0 || ticked < total || !status.unstagedFiles.isEmpty {
                    MenuEntry(total == 1 ? "Commit 1 file" : "Commit all \(total) files", icon: Icons.commitDot, hint: ticked == 0 ? "⌘⏎" : nil) { Task { await appState.commitFromBox(in: project, all: true) } }
                        .disabled(isMessageEmpty)
                }
                MenuEntry("Add to last commit", icon: Icons.stage, hint: "Amend") { Task { await appState.commitFromBox(in: project, amend: true) } }
                    .disabled(status.headSubject == nil || (ticked == 0 && isMessageEmpty))
                MenuEntry.divider
                MenuEntry("Undo last commit…", icon: Icons.undo) { dialogs.undoCommit = true }
                    .disabled(project.commitLog.count < 2)
            } label: {
                Image(icon: Icons.chevronDown)
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .disabled(project.gitBusy != nil)
            .help("More ways to commit")
            .accessibilityLabel("More ways to commit")
        }
        .font(.app(size: 13, weight: .medium))
        .foregroundStyle(canCommit ? Color.white : Theme.textSecondary)
        .frame(height: 34)
        // Grey rather than pale blue, whose white words could not be read.
        .background(canCommit ? Theme.accent : Theme.disabledFill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { buttonWidth = $0 }
    }
}

// MARK: - Branch bar

private struct BranchBar: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let status: GitStatus
    let dialogs: ChangesDialogs

    @State private var width: CGFloat = 0

    private var hasRemote: Bool { !(status.remotes ?? []).isEmpty }

    /// "Up to date with origin", "1 commit to push"…
    private var sync: String {
        guard status.branch != nil else { return "Not on a branch" }
        guard hasRemote else { return "No remote" }
        guard let upstream = status.upstream else { return "Not published yet" }
        let ahead = status.ahead ?? 0, behind = status.behind ?? 0
        func commits(_ n: Int) -> String { "\(n) commit\(n == 1 ? "" : "s")" }
        if ahead > 0, behind > 0 { return "\(ahead) to push, \(behind) to pull" }
        if ahead > 0 { return "\(commits(ahead)) to push" }
        if behind > 0 { return "\(commits(behind)) to pull" }
        return "Up to date with \(upstream.split(separator: "/").first.map(String.init) ?? upstream)"
    }

    var body: some View {
        HStack(spacing: 8) {
            branchMenu
                .layoutPriority(1)
            // A narrow bar keeps the branch and drops the rest's words.
            if width > 400 {
                Text(sync)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .help(status.upstream.map { "Compared with \($0), as of the last refresh" } ?? "")
            }
            Spacer(minLength: 4)
            buttons(labels: width > 520)
                .fixedSize()
                .disabled(project.gitBusy != nil)
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .frame(height: 52)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.surface)
        .hairline(.bottom)
    }

    private func buttons(labels: Bool) -> some View {
        HStack(spacing: 8) {
            barButton("Refresh", icon: Icons.refresh, labels: labels, help: hasRemote ? "Check for new commits and reload the changes" : "Reload the changes") {
                Task { await appState.refreshChanges(in: project) }
            }
            barButton("Pull", icon: Icons.arrowDown, labels: labels, help: status.upstream == nil ? "This branch isn’t on a remote yet" : "Get new commits from \(status.upstream ?? "") (right-click to rebase)") {
                Task { await appState.pull(rebase: false, in: project) }
            }
            .disabled(status.upstream == nil)
            .rightClickMenu {
                MenuEntry("Pull", icon: Icons.arrowDown) { Task { await appState.pull(rebase: false, in: project) } }
                MenuEntry("Pull and rebase", icon: Icons.arrowDown) { Task { await appState.pull(rebase: true, in: project) } }
            }
            barButton("Push", icon: Icons.send, labels: labels, help: "Send your commits to the remote") { dialogs.push = true }
                .disabled(status.branch == nil || status.head == nil)
        }
    }

    private func barButton(_ title: String, icon: String, labels: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(icon: icon).font(.system(size: 11, weight: .medium))
                if labels { Text(title).fixedSize() }
            }
        }
        .buttonStyle(.bar)
        .help(labels ? help : "\(title): \(help)")
        .accessibilityLabel(title)
    }

    private var branchMenu: some View {
        MenuButton(width: 250) {
            BranchMenu.entries(project: project, appState: appState) { dialogs.newBranch = true }
        } label: {
            HStack(spacing: 6) {
                Image(icon: Icons.branch)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text(status.branch ?? "No branch")
                    .font(.app(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(icon: Icons.chevronDown)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .hoverHighlight(radius: 7)
            .contentShape(Rectangle())
        }
        .disabled(project.gitBusy != nil)
        .padding(.leading, -6)
        .help("Switch branches")
        .accessibilityLabel("Switch branches, now on \(status.branch ?? "no branch")")
    }
}

// MARK: - Cards

private struct CardHeader: View {
    @Environment(AppState.self) private var appState
    let project: ProjectState
    let card: ChangeCard
    let isCollapsed: Bool
    let dialogs: ChangesDialogs
    let toggle: () -> Void

    @State private var width: CGFloat = 0

    private var file: GitFileStatus? { project.gitStatus?.files.first { $0.path == card.path } }
    private var isIncluded: Bool { project.pendingInclude[card.id] ?? card.staged }

    var body: some View {
        HStack(spacing: 8) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(icon: Icons.chevronDown)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.textTertiary)
                        .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        .frame(width: 13)
                    if width > 300 {
                        Image(icon: Icons.fileType(card.path))
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 16)
                    }
                    path
                        .lineLimit(1)
                        .truncationMode(.head)
                    if width > 240 {
                        LineCounts(added: card.additions, removed: card.deletions)
                    }
                    if width > 480, !card.staged, let file, file.inIndex, !file.isConflicted {
                        Text("Edited again after you included it")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textTertiary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(card.file?.renamedFrom.map { "\(card.path)\nRenamed from \($0)" } ?? card.path)
            .accessibilityLabel("\(card.path), \(ChangesStatus.label(for: card.code)), \(isCollapsed ? "collapsed" : "expanded")")
            CheckBox(isOn: isIncluded, label: "Include", showsLabel: width > 420) {
                if let file { appState.setIncluded(!isIncluded, files: [file], from: card.staged, in: project) }
            }
            if let file {
                MoreMenu(label: "More for this file") {
                    fileMenu(file, staged: card.staged, project: project, dialogs: dialogs, appState: appState)
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var path: Text {
        let name = (card.path as NSString).lastPathComponent
        let directory = String(card.path.dropLast(name.count))
        return Text(verbatim: directory).font(.app(size: 13)).foregroundStyle(Theme.textSecondary)
            + Text(verbatim: name).font(.app(size: 13, weight: .medium)).foregroundStyle(Theme.textPrimary)
    }
}

/// Nothing to commit: what is left to do is push.
private struct CleanPage: View {
    let project: ProjectState
    let status: GitStatus
    let dialogs: ChangesDialogs

    private var ahead: Int { status.ahead ?? 0 }
    private var hasRemote: Bool { !(status.remotes ?? []).isEmpty }
    private var branch: String { status.branch ?? "this commit" }
    private var remote: String { status.upstream?.split(separator: "/").first.map(String.init) ?? "the remote" }

    var body: some View {
        VStack(spacing: 8) {
            Image(icon: status.head == nil ? Icons.file : Icons.check)
                .font(.system(size: 24))
                .foregroundStyle(status.head == nil ? Theme.textTertiary : Theme.success)
            Text(status.head == nil ? "No changes yet" : "Everything is committed")
                .font(.app(size: 14, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(detail)
                .font(Theme.Font.secondary)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if ahead > 0, project.commitLog.count > 1 {
                    Button("Undo commit") { dialogs.undoCommit = true }
                        .buttonStyle(.outline)
                }
                if ahead > 0 {
                    Button("Push \(ahead) commit\(ahead == 1 ? "" : "s")") { dialogs.push = true }
                        .buttonStyle(.primary)
                } else if status.head != nil, status.branch != nil, status.upstream == nil, hasRemote {
                    Button("Publish branch") { dialogs.push = true }
                        .buttonStyle(.primary)
                }
            }
            .disabled(project.gitBusy != nil)
            .padding(.top, 8)
        }
        .padding(24)
        .frame(maxWidth: 460)
    }

    private var detail: String {
        if status.head == nil { return "Files you or the agent add show up here." }
        if ahead == 1 { return "“\(ChatState.clip(status.headSubject ?? "", 60))” is on \(branch), but not on \(remote) yet." }
        if ahead > 1 { return "\(ahead) commits are on \(branch), but not on \(remote) yet." }
        if status.upstream == nil {
            return hasRemote && status.branch != nil ? "\(branch) is only on this computer so far." : "Your work is saved on \(branch)."
        }
        if let behind = status.behind, behind > 0 { return "\(remote) has \(behind) newer commit\(behind == 1 ? "" : "s"). Pull to get \(behind == 1 ? "it" : "them")." }
        return "\(branch) is up to date with \(remote)."
    }
}

// MARK: - Status names

/// What a git status letter means, shared with the Inspector Files tab.
enum ChangesStatus {
    static func label(for code: String) -> String {
        switch code {
        case "M": return "Edited"
        case "A", "?": return "New"
        case "D": return "Deleted"
        case "R": return "Renamed"
        case "C": return "Copied"
        case "T": return "Type changed"
        case "U": return "Conflict"
        case "!": return "Ignored"
        default: return "Changed"
        }
    }

    static func tint(for code: String) -> Color {
        switch code {
        case "M", "T": return Theme.warning
        case "A", "?": return Theme.success
        case "D", "U": return Theme.danger
        case "R", "C": return Theme.accent
        default: return Theme.textTertiary
        }
    }
}
