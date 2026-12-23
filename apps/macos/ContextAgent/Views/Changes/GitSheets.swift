import SwiftUI

// The Changes page's windows: push, a new branch, and committing one file.

/// The windows' shared frame: a title, a line under it, content, and the
/// buttons at the bottom right.
private struct GitWindow<Content: View, Buttons: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.app(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Text(subtitle)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
            HStack(spacing: 8) { buttons }
        }
        .padding(20)
        .frame(width: 400)
        .background(Theme.sheet)
    }
}

/// A quiet box: the commits, the remote, git's words.
private struct GitWell<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        content
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surfaceSunken, in: shape)
            .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
    }
}

private extension View {
    /// A text field or editor in the windows' style.
    func gitField(focused: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return self
            .font(Theme.Font.secondary)
            .foregroundStyle(Theme.textPrimary)
            .background(Theme.surface, in: shape)
            .overlay(shape.strokeBorder(focused ? Theme.accent : Theme.borderStrong, lineWidth: 1))
    }
}

// MARK: - Push

/// Push: the commits about to go and one button. The remote, the branch and
/// the rarer settings are under "Options". A push that is behind the remote
/// offers Pull; a branch without an upstream is published.
struct PushSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let project: ProjectState

    private struct Failure {
        enum Reason {
            /// The remote branch has commits this one lacks.
            case behind
            /// Overwrite refused: someone pushed since the last fetch.
            case stale
            case other
        }

        var reason: Reason
        var output: String

        init(_ message: String) {
            output = message.replacingOccurrences(of: "git push failed: ", with: "")
            if message.contains("stale info") {
                reason = .stale
            } else if message.contains("fetch first") || message.contains("non-fast-forward") {
                reason = .behind
            } else {
                reason = .other
            }
        }
    }

    @State private var remote: String
    @State private var branch: String
    @State private var remember: Bool
    @State private var overwrite = false
    @State private var showsOptions = false
    @State private var failure: Failure?
    @State private var working: String?
    @FocusState private var branchFocused: Bool

    init(project: ProjectState) {
        self.project = project
        let status = project.gitStatus
        let target = Self.upstreamTarget(status)
        _remote = State(initialValue: target?.remote ?? status?.remotes?.first?.name ?? "")
        _branch = State(initialValue: target?.branch ?? status?.branch ?? "")
        _remember = State(initialValue: target == nil)
    }

    /// `origin/feature/x` split at the remote's name.
    private static func upstreamTarget(_ status: GitStatus?) -> (remote: String, branch: String)? {
        guard let upstream = status?.upstream else { return nil }
        let names = (status?.remotes ?? []).map(\.name).sorted { $0.count > $1.count }
        guard let remote = names.first(where: { upstream.hasPrefix($0 + "/") }) else { return nil }
        return (remote, String(upstream.dropFirst(remote.count + 1)))
    }

    private var status: GitStatus? { project.gitStatus }
    private var remotes: [GitRemote] { status?.remotes ?? [] }
    private var local: String { status?.branch ?? "HEAD" }
    private var target: String { "\(remote)/\(branch.trimmingCharacters(in: .whitespaces))" }
    private var targetsUpstream: Bool { target == status?.upstream }
    private var isPublishing: Bool { status?.upstream == nil }
    private var ahead: Int { status?.ahead ?? 0 }
    /// The upstream has everything already.
    private var nothingToPush: Bool { targetsUpstream && ahead == 0 && !overwrite }
    private var canPush: Bool {
        working == nil && !nothingToPush && !remote.isEmpty && !branch.trimmingCharacters(in: .whitespaces).isEmpty && status?.branch != nil
    }

    var body: some View {
        GitWindow(title: title, subtitle: subtitle) {
            if remotes.isEmpty {
                noRemote
            } else {
                if let failure {
                    outputBox(failure.output)
                } else if targetsUpstream {
                    commits
                } else if let entry = remotes.first(where: { $0.name == remote }), !showsOptions {
                    GitWell {
                        HStack(spacing: 8) {
                            Image(icon: Icons.browser).foregroundStyle(Theme.textSecondary)
                            Text(verbatim: entry.name).foregroundStyle(Theme.textPrimary)
                            Text(verbatim: Self.address(entry.url))
                                .foregroundStyle(Theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .font(Theme.Font.secondary)
                    }
                }
                if showsOptions { options }
            }
        } buttons: {
            if !remotes.isEmpty { optionsToggle }
            Spacer(minLength: 0)
            if let working {
                BrailleSpinner(size: 13, tint: Theme.textSecondary)
                    .accessibilityLabel(working)
            }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.outline)
            primaryButton
        }
        .onChange(of: target) { failure = nil }
        .onChange(of: overwrite) { failure = nil }
    }

    private var title: String {
        if remotes.isEmpty { return "No remote to push to" }
        if failure != nil { return "Couldn’t push to \(target)" }
        if isPublishing { return "Publish \(local)" }
        guard targetsUpstream else { return "Push to \(target)" }
        if ahead == 0 { return overwrite ? "Overwrite \(target)" : "Nothing to push" }
        return "Push \(ahead) commit\(ahead == 1 ? "" : "s")"
    }

    private var subtitle: String {
        if remotes.isEmpty {
            return "\(project.name) isn’t connected to a remote yet. Run this in the Terminal with your repository’s address, then check again."
        }
        if let failure {
            switch failure.reason {
            case .behind: return "Someone pushed commits you don’t have yet." + (targetsUpstream ? " Pull them first, then push again." : " Get them into \(local) first, then push again.")
            case .stale: return "Someone pushed since your last refresh, so nothing was overwritten. Refresh and look at their commits first."
            case .other: return "Git said:"
            }
        }
        if isPublishing { return "This branch isn’t on a remote yet. Publishing adds it to \(remote)." }
        if nothingToPush { return "\(target) already has all your commits." }
        return "From \(local) to \(target)"
    }

    @ViewBuilder
    private var primaryButton: some View {
        if remotes.isEmpty {
            Button("Check again") {
                run("Checking") { await project.refreshGit() }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.primary)
            .disabled(working != nil)
        } else if failure?.reason == .behind, targetsUpstream, !overwrite {
            Button("Pull") {
                run("Pulling") {
                    if await appState.pull(rebase: false, in: project) { failure = nil }
                }
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.primary)
            .disabled(working != nil)
        } else {
            Button(overwrite ? "Overwrite and push" : (isPublishing ? "Publish branch" : "Push")) { push() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(AppButtonStyle(kind: overwrite ? .destructive : .primary))
                .disabled(!canPush)
        }
    }

    // MARK: Parts

    /// The newest four, then how many more.
    @ViewBuilder
    private var commits: some View {
        let list = project.unpushedCommits.prefix(ahead)
        if ahead > 0, !list.isEmpty {
            GitWell {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(list.prefix(4)) { entry in
                        HStack(spacing: 8) {
                            Image(icon: Icons.commitDot)
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.textSecondary)
                            Text(verbatim: entry.subject)
                                .font(Theme.Font.secondary)
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: entry.short)
                                .font(Theme.Font.monoSmall)
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    if ahead > 4 {
                        Text("and \(ahead - 4) more")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
            }
        }
    }

    private var noRemote: some View {
        GitWell {
            HStack {
                Text(verbatim: "git remote add origin <address>")
                    .font(Theme.Font.mono)
                    .foregroundStyle(Theme.textPrimary)
                    .selectableText()
                Spacer(minLength: 8)
                CopyButton(text: "git remote add origin ", label: "Copy command")
            }
        }
    }

    private var optionsToggle: some View {
        Button {
            showsOptions.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(icon: Icons.chevronRight)
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(showsOptions ? 90 : 0))
                Text("Options")
            }
            .font(Theme.Font.secondary)
            .foregroundStyle(Theme.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(showsOptions ? "expanded" : "collapsed")
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Remote").foregroundStyle(Theme.textSecondary)
                    MenuPicker("Remote", selection: $remote, options: remotes.map { .init(value: $0.name, title: "\($0.name)  \(Self.address($0.url))") })
                }
                GridRow {
                    Text("Branch").foregroundStyle(Theme.textSecondary)
                    TextField("Branch", text: $branch)
                        .textFieldStyle(.plain)
                        .focused($branchFocused)
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .gitField(focused: branchFocused)
                }
            }
            .font(Theme.Font.secondary)
            VStack(alignment: .leading, spacing: 10) {
                option("Remember this remote for \(local)", detail: "Pull and Push use it from now on", isOn: $remember)
                option("Overwrite \(target)", detail: overwrite ? "Replaces the commits there, unless someone pushed since your last refresh." : nil, isOn: $overwrite, warns: true)
            }
        }
        .disabled(working != nil)
    }

    private func option(_ title: String, detail: String?, isOn: Binding<Bool>, warns: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 9) {
            CheckBox(isOn: isOn.wrappedValue, label: title) { isOn.wrappedValue.toggle() }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textPrimary)
                if let detail {
                    Text(detail)
                        .font(Theme.Font.caption)
                        .foregroundStyle(warns ? Theme.warning : Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { isOn.wrappedValue.toggle() }
        }
    }

    private func outputBox(_ text: String) -> some View {
        GitWell {
            ViewThatFits(in: .vertical) {
                output(text)
                ScrollView { output(text) }
            }
            .frame(maxHeight: 140)
        }
    }

    private func output(_ text: String) -> some View {
        Text(verbatim: text.replacingOccurrences(of: "\t", with: " "))
            .font(Theme.Font.monoSmall)
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .selectableText()
    }

    /// `https://user@github.com/acme/app.git` → `github.com/acme/app`.
    static func address(_ url: String) -> String {
        var text = url
        if let scheme = text.range(of: "://") {
            text = String(text[scheme.upperBound...])
            if let at = text.firstIndex(of: "@"), at < (text.firstIndex(of: "/") ?? text.endIndex) { text = String(text[text.index(after: at)...]) }
        } else if text.hasPrefix("git@") {
            text = text.dropFirst(4).replacingOccurrences(of: ":", with: "/")
        }
        return text.hasSuffix(".git") ? String(text.dropLast(4)) : text
    }

    // MARK: Actions

    private func run(_ label: String, _ body: @escaping () async -> Void) {
        working = label
        Task {
            await body()
            working = nil
        }
    }

    private func push() {
        failure = nil
        let remote = remote, name = branch.trimmingCharacters(in: .whitespaces)
        // `local:remote` when the two names differ.
        let refspec = name == local ? name : "\(local):\(name)"
        run("Pushing") {
            do {
                let text = try await appState.push(remote: remote, branch: refspec, setUpstream: remember, force: overwrite, in: project)
                appState.toasts.show("Pushed \(local) to \(remote)/\(name).", kind: .success, details: text.isEmpty ? nil : text)
                dismiss()
            } catch {
                failure = Failure(error.localizedDescription)
            }
        }
    }
}

// MARK: - New branch

/// A name; the branch starts at the current commit and is switched to.
struct NewBranchSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let project: ProjectState

    @State private var name = ""
    @FocusState private var focused: Bool

    private var branch: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        GitWindow(
            title: "New branch",
            subtitle: "Starts from your latest commit" + (project.gitStatus?.branch.map { " on \($0)" } ?? "") + ". Uncommitted changes come with you."
        ) {
            TextField("Branch name", text: $name)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { create() }
                .padding(.horizontal, 10)
                .frame(height: 32)
                .gitField(focused: focused)
        } buttons: {
            Spacer(minLength: 0)
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.outline)
            Button("Create and switch") { create() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primary)
                .disabled(branch.isEmpty)
        }
        .onAppear { focused = true }
    }

    private func create() {
        guard !branch.isEmpty else { return }
        dismiss()
        Task { await appState.checkout(branch, create: true, in: project) }
    }
}

// MARK: - Commit one file

/// Commits one file, whatever else is ticked, with a message that starts
/// from its name.
struct CommitFileSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let project: ProjectState
    let file: GitFileStatus

    @State private var message: String
    @State private var committing = false
    @FocusState private var focused: Bool

    init(project: ProjectState, file: GitFileStatus) {
        self.project = project
        self.file = file
        let verb: String
        switch file.code {
        case "A", "?": verb = "Add"
        case "D": verb = "Remove"
        case "R": verb = "Rename"
        default: verb = "Update"
        }
        _message = State(initialValue: "\(verb) \((file.path as NSString).lastPathComponent)")
    }

    private var name: String { (file.path as NSString).lastPathComponent }
    private var text: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        GitWindow(title: "Commit only \(name)", subtitle: "Your other changes stay as they are.") {
            VStack(spacing: 12) {
                GitWell {
                    HStack(spacing: 8) {
                        Image(icon: Icons.fileType(file.path)).foregroundStyle(Theme.textSecondary)
                        (Text(verbatim: String(file.path.dropLast(name.count))).foregroundStyle(Theme.textSecondary)
                            + Text(verbatim: name).foregroundStyle(Theme.textPrimary))
                            .lineLimit(1)
                            .truncationMode(.head)
                        Spacer(minLength: 8)
                        LineCounts(added: file.insertions, removed: file.deletions)
                    }
                    .font(Theme.Font.secondary)
                }
                TextEditor(text: $message)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .frame(height: 56)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 8)
                    .gitField(focused: focused)
                    .accessibilityLabel("Commit message")
            }
        } buttons: {
            Spacer(minLength: 0)
            if committing { BrailleSpinner(size: 13, tint: Theme.textSecondary) }
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.outline)
            Button("Commit 1 file" + (project.gitStatus?.branch.map { " to \($0)" } ?? "")) { commit() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.primary)
                .disabled(committing || text.isEmpty)
        }
        .onAppear { focused = true }
    }

    private func commit() {
        committing = true
        Task {
            defer { committing = false }
            if await appState.commit(message: text, paths: [file.path], in: project) != nil { dismiss() }
        }
    }
}
