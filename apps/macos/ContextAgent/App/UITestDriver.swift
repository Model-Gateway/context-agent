import SwiftUI
import AppKit
import ApplicationServices
import Foundation

/// Scripted self-test (`--autotest <dir>`, ARCHITECTURE.md "Self-test mode").
///
/// Drives `AppState` exactly like a user would — wait for the backend, open
/// the project, start a chat, send a prompt, wait for `task/finished`, open
/// the model picker, visit the Changes and Project tabs — and captures a PNG
/// of the main window after each step with
/// `NSView.bitmapImageRepForCachingDisplay` + `cacheDisplay` (no screen
/// recording permission needed). It writes `result.json`
/// (`{ok, steps, transcriptItems, transcript, error}`) into the directory,
/// logs every step to stderr and exits 0 on success, 1 on failure.
@MainActor
enum UITestDriver {
    static let prompt = "Summarize this repository in three bullet points"
    /// Poll interval for every wait (100 ms).
    static let pollInterval: UInt64 = 100_000_000
    static let windowTimeout: TimeInterval = 15
    static let backendTimeout: TimeInterval = 90
    static let taskTimeout: TimeInterval = 180
    /// How long the backend gets to shut down cleanly before the process exits.
    static let shutdownTimeout: TimeInterval = 6

    /// One scripted step, as written to `result.json`.
    struct Step: Encodable {
        var name: String
        var ok: Bool
        var detail: String?
        var screenshot: String?
        var elapsedMs: Int
    }

    struct Result: Encodable {
        var ok: Bool
        var steps: [Step]
        /// Number of committed transcript items in the test chat.
        var transcriptItems: Int
        /// One short label per transcript item ("user", "assistant", "tools(2)", "outcome(completed)").
        var transcript: [String]
        var error: String?
        var screenshots: [String]
        var directory: String
        var project: String?
        var finishedAt: String
    }

    /// True once the script has been started (by either entry point below).
    private(set) static var hasStarted = false

    /// Starts the self-test when `--autotest <dir>` was given; a no-op
    /// otherwise and when it already runs. Called from `ContextAgentApp`
    /// after `startBackend()` returned in the first window's `.task`.
    static func startIfRequested(_ appState: AppState) {
        guard LaunchOptions.current.isAutotest, !hasStarted else { return }
        hasStarted = true
        Task { @MainActor in
            await run(appState: appState)
        }
    }

    /// Fallback entry point armed from `ContextAgentApp.init` when `--autotest`
    /// was given: if no window appeared after `windowTimeout` (SwiftUI does not
    /// open the launch window while the console is locked, for example), the
    /// backend is started and the script runs anyway so the run fails fast
    /// with a diagnosis in `result.json` instead of hanging until the caller's
    /// timeout. A no-op when the normal entry point ran first.
    static func armWindowWatchdog(_ appState: AppState) {
        guard LaunchOptions.current.isAutotest else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(windowTimeout * 1_000_000_000))
            guard !hasStarted else { return }
            hasStarted = true
            FileHandle.standardError.write(Data("[autotest] no window appeared within \(Int(windowTimeout)) s; starting the backend and the script from the watchdog\n".utf8))
            await appState.startBackend()
            await run(appState: appState)
        }
    }

    /// Whether the login session's screen is locked (`CGSessionCopyCurrentDictionary`).
    /// A locked console is the usual reason the launch window never appears.
    static func screenIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        if let flag = session["CGSSessionScreenIsLocked"] as? Bool { return flag }
        if let number = session["CGSSessionScreenIsLocked"] as? NSNumber { return number.boolValue }
        return false
    }

    /// Runs the whole script and terminates the process. Returns only when
    /// `--autotest` was not given.
    static func run(appState: AppState) async {
        guard let directory = LaunchOptions.current.autotestURL else { return }
        let session = Session(appState: appState, directory: directory)
        let ok = await session.run()
        await session.finish(ok: ok)
    }
}

// MARK: - Session

@MainActor
private final class Session {
    private let appState: AppState
    private let directory: URL
    private var steps: [UITestDriver.Step] = []
    /// The step whose action is running (`note` / `fail` / `capture` annotate it).
    private var current: UITestDriver.Step?
    private var screenshots: [String] = []
    private var error: String?
    private var projectRoot: String?
    private var chat: ChatState?
    private let startedAt = Date()

    init(appState: AppState, directory: URL) {
        self.appState = appState
        self.directory = directory
    }

    // MARK: Script

    /// Every step in order; stops at the first failure.
    func run() async -> Bool {
        log("self-test started; output directory \(directory.path)")
        let bench: [(String, () async -> Bool)] = [
            ("prepare-directory", prepareDirectory),
            ("wait-for-window", waitForWindow),
            ("wait-for-backend", waitForBackend),
            ("open-project", openProject),
            ("02-empty-chat", { await self.newChat(screenshot: "02-empty-chat.png") }),
            ("send-prompt", sendPrompt),
            ("wait-for-finish", waitForFinish),
            ("perf-bench", perfBench),
        ]
        let script: [(String, () async -> Bool)] = ProcessInfo.processInfo.environment["CTX_PERFBENCH"] == "1" ? bench : [
            ("prepare-directory", prepareDirectory),
            ("wait-for-window", waitForWindow),
            ("wait-for-backend", waitForBackend),
            ("open-project", openProject),
            ("01-welcome", { await self.showWelcome(screenshot: "01-welcome.png") }),
            ("01b-projects", { await self.selectTab(.projects, screenshot: "01b-projects.png") }),
            ("02-empty-chat", { await self.newChat(screenshot: "02-empty-chat.png") }),
            ("02b-attachments", { await self.attachments(screenshot: "02b-attachments.png", card: "02c-attachment-card.png") }),
            ("send-prompt", sendPrompt),
            ("03-running", { await self.captureWhenLive(maxWait: 1.5, screenshot: "03-running.png") }),
            ("wait-for-finish", waitForFinish),
            ("04-finished", { await self.captureFinished(after: 1.0, screenshot: "04-finished.png") }),
            ("05-model-picker", { await self.modelPicker(screenshot: "05-model-picker.png") }),
            ("05c-home", { await self.homeLook() }),
            ("05d-effort", { await self.effortLook() }),
            ("05e-strip-menus", { await self.stripMenus() }),
            ("06-changes", { await self.changesTab(screenshot: "06-changes.png") }),
            ("06b-changes-find", { await self.changesFind(screenshot: "06b-changes-find.png") }),
            ("06c-changes-git", { await self.changesGit() }),
            ("06d-changes-look", { await self.changesLook() }),
            ("06e-changes-row-clicks", { await self.changesRowClicks() }),
            ("04b-chat-states", { await self.chatStates() }),
            ("04c-chat-floating-composer", { await self.floatingComposer() }),
            ("06f-menus", { await self.menus() }),
            ("06g-change-marks", { await self.changeMarks("services/api/app.py") }),
            ("07-project", { await self.selectTab(.project, screenshot: "07-project.png") }),
            ("08-worktree", { await self.worktree(screenshot: "08-worktree.png") }),
            ("08b-editor-mode", { await self.editorMode("services/api/app.py", name: (74, 7, 11), query: "def ", prefix: "08b-editor") }),
            ("08c-editor-chat", { await self.editorChat() }),
            ("09-editor-rust", { await self.editorHighlighting("crates/lsp/src/catalog.rs", screenshot: "09-editor-rust.png") }),
            ("09b-editor-swift", { await self.editorHighlighting("apps/macos/ContextAgent/Views/Editor/TreeSitterHighlighter.swift", screenshot: "09b-editor-swift.png") }),
            ("09c-editor-find", { await self.editorFind("crates/lsp/src/catalog.rs", screenshot: "09c-editor-find.png") }),
            ("09d-find-in-files", { await self.findInFiles("TreeSitterHighlighter", screenshot: "09d-find-in-files.png") }),
            ("09e-open-file", { await self.openFileFromOutside("README.md") }),
            ("09f-file-operations", { await self.fileOperations(screenshot: "09f-file-operations.png") }),
            ("09g-editor-mode", { await self.editorMode("crates/lsp/src/catalog.rs", name: (14, 12, 12), query: "TreeSitterHighlighter", prefix: "09g-editor") }),
            ("09h-editor-left-edge", { await self.editorLeftEdge() }),
            ("10-profile", { await self.profilePage(screenshot: "10-profile.png", compact: "10b-profile-compact.png") }),
            ("11-sidebar", { await self.rightSidebar() }),
            ("11b-sidebar-reorder", { await self.sidebarReorder() }),
            ("12-window", { await self.windowFrame() }),
            ("click-search", clickSearchField),
            ("double-click-bar", doubleClickTopBar),
        ]
        // CTX_AUTOTEST_ONLY=09c-editor-find,09d-find-in-files runs the setup
        // steps and only the named ones: one screen, without the whole tour.
        let only = Set((ProcessInfo.processInfo.environment["CTX_AUTOTEST_ONLY"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let setup: Set<String> = ["prepare-directory", "wait-for-window", "wait-for-backend", "open-project"]
        for (name, action) in script where only.isEmpty || setup.contains(name) || only.contains(name) {
            let began = Date()
            current = UITestDriver.Step(name: name, ok: false, detail: nil, screenshot: nil, elapsedMs: 0)
            let ok = await action()
            var step = current ?? UITestDriver.Step(name: name, ok: ok, detail: nil, screenshot: nil, elapsedMs: 0)
            step.ok = ok
            step.elapsedMs = Int(Date().timeIntervalSince(began) * 1000)
            steps.append(step)
            current = nil
            if ok {
                log("ok   \(name) (\(step.elapsedMs) ms)\(step.detail.map { " — " + $0 } ?? "")")
            } else {
                let detail = step.detail ?? "failed"
                if error == nil { error = "\(name): \(detail)" }
                log("FAIL \(name): \(detail)")
                return false
            }
        }
        return true
    }

    /// Writes `result.json`, stops the backend and exits the process.
    func finish(ok: Bool) async {
        writeResult(ok: ok)
        let total = Int(Date().timeIntervalSince(startedAt))
        log(ok ? "self-test passed in \(total) s" : "self-test FAILED in \(total) s: \(error ?? "unknown error")")
        await stopBackend()
        if ok {
            NSApp.terminate(nil)
            // `terminate` normally never returns; make the exit code deterministic if it does.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            exit(0)
        } else {
            exit(1)
        }
    }

    // MARK: Steps

    private func prepareDirectory() async -> Bool {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return true
        } catch {
            return fail("could not create \(directory.path): \(error.localizedDescription)")
        }
    }

    private func waitForWindow() async -> Bool {
        let deadline = Date().addingTimeInterval(UITestDriver.windowTimeout)
        while Date() < deadline {
            if let window = mainWindow(), let view = window.contentView, view.bounds.width > 0, view.bounds.height > 0 {
                return note("\(Int(view.bounds.width))×\(Int(view.bounds.height)) pt")
            }
            await sleep(nanoseconds: UITestDriver.pollInterval)
        }
        let hint = UITestDriver.screenIsLocked()
            ? "the screen is locked, so SwiftUI did not open the launch window; unlock the session and run again"
            : "\(NSApp.windows.count) NSApp windows, none visible"
        return fail("no visible window after \(Int(UITestDriver.windowTimeout)) s — \(hint)")
    }

    private func waitForBackend() async -> Bool {
        let deadline = Date().addingTimeInterval(UITestDriver.backendTimeout)
        while Date() < deadline {
            switch appState.connection {
            case .ready(let result):
                return note("ctx \(result.ctxVersion) · protocol \(result.protocolVersion)\(result.mock ? " · mock" : "") · model \(result.model.name)")
            case .failed(let failure):
                if appState.backendStarting { break }
                return fail("backend failure — \(failure.title): \(Self.clip(failure.detail, 600)); stderr: \(Self.clip(appState.backend.stderrLog.suffix(8).joined(separator: " | "), 600))")
            case .connecting:
                break
            }
            await sleep(nanoseconds: UITestDriver.pollInterval)
        }
        return fail("backend not ready after \(Int(UITestDriver.backendTimeout)) s (state: \(appState.connectionLabel))")
    }

    private func openProject() async -> Bool {
        let url = LaunchOptions.current.projectURL ?? Self.defaultProjectURL()
        await appState.openProject(url: url)
        guard let project = appState.selectedProject else {
            return fail("project did not open: \(url.path)")
        }
        projectRoot = project.root
        return note("\(project.name) at \(project.root) · \(project.info.fileCount) files · model \(project.info.model)")
    }

    private func showWelcome(screenshot: String) async -> Bool {
        appState.sidebarItem = .welcome
        await settle()
        return capture(screenshot)
    }

    private func newChat(screenshot: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        appState.select(project: project.id, restoreSession: false)
        appState.newChat()
        await settle()
        guard appState.selectedSessionId == nil, appState.sidebarItem == .chat else {
            return fail("new chat did not reach the empty state (session \(appState.selectedSessionId ?? "nil"), tab \(appState.sidebarItem.rawValue))")
        }
        return capture(screenshot)
    }

    /// Attaches a few of the project's files to the empty-state draft,
    /// captures the composer chips, renders the first chip's hover card in
    /// its panel (hover cannot be scripted), then clears the draft again.
    private func attachments(screenshot: String, card: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        let root = project.rootURL
        let candidates = ["README.md", "Cargo.toml", "docs", "crates"]
            .map { root.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard let first = candidates.first else { return note("no README.md / Cargo.toml / docs / crates in the project; skipped") }
        appState.pendingAttachments[project.id] = ComposerAttachment.appending(candidates, to: [])
        defer { appState.pendingAttachments[project.id] = nil }
        await settle(seconds: 0.8)
        guard capture(screenshot) else { return false }
        let attachment = ComposerAttachment(url: first)
        let preview = await AttachmentPreview.load(attachment)
        guard let window = mainWindow(), let anchor = window.contentView else { return fail("no window to anchor the card") }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(seconds: 0.3)
        HoverCardPanel.shared.show(AttachmentHoverCard(attachment: attachment, preview: preview), beside: anchor)
        await settle(seconds: 0.6)
        defer { HoverCardPanel.shared.hide() }
        guard capturePanel(card) else { return false }
        return note("\(candidates.count) attachments · card for \(attachment.name): \(preview.meta.joined(separator: " · "))")
    }

    /// Writes the visible hover-card panel to `name`.
    private func capturePanel(_ name: String) -> Bool {
        guard let panelView = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible })?.contentView,
              let rep = panelView.bitmapImageRepForCachingDisplay(in: panelView.bounds) else {
            return fail("the hover card panel did not appear")
        }
        panelView.cacheDisplay(in: panelView.bounds, to: rep)
        guard let data = rep.representation(using: .png, properties: [:]) else {
            return fail("could not encode \(name)")
        }
        do {
            try data.write(to: directory.appendingPathComponent(name), options: .atomic)
        } catch {
            return fail("could not write \(name): \(error.localizedDescription)")
        }
        screenshots.append(name)
        current?.screenshot = name
        return true
    }

    /// `CTX_PERFBENCH=1`: grows the chat and measures it (`PerfBench`),
    /// writing `perf.json` and a screenshot of the grown chat.
    private func perfBench() async -> Bool {
        guard let chat else { return fail("no chat") }
        let phases = await PerfBench.run(appState: appState, chat: chat) { log($0) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try encoder.encode(phases).write(to: directory.appendingPathComponent("perf.json"), options: .atomic)
        } catch {
            return fail("could not write perf.json: \(error.localizedDescription)")
        }
        _ = capture("perf-grown.png")
        return note("\(phases.count) phases, \(chat.transcript.count) items")
    }

    private func sendPrompt() async -> Bool {
        await appState.send(UITestDriver.prompt)
        guard let chat = appState.selectedChat else {
            return fail("send did not create a session (connection: \(appState.connectionLabel))")
        }
        self.chat = chat
        if let lastError = chat.lastError, !chat.status.isRunning {
            return fail("task/run failed: \(lastError)")
        }
        return note("session \(chat.sessionId) · status \(Self.describe(chat.status))")
    }

    /// Captures as soon as the run shows something live (streaming text or a
    /// tool call), at the latest after `maxWait`: the mock finishes a whole
    /// run in about a second, so a fixed delay would only ever show the end.
    private func captureWhenLive(maxWait: TimeInterval, screenshot: String) async -> Bool {
        let deadline = Date().addingTimeInterval(maxWait)
        var sawLive = false
        while Date() < deadline, let chat {
            if !chat.status.isRunning { break }
            if chat.live != nil || chat.liveTools != nil {
                sawLive = true
                break
            }
            await sleep(nanoseconds: 50_000_000)
        }
        // Let SwiftUI render the live content (deltas flush every 33 ms).
        if sawLive { await settle(seconds: 0.2) }
        if let chat { _ = note("status \(Self.describe(chat.status))\(sawLive ? " · live content on screen" : "")") }
        return capture(screenshot)
    }

    /// Settles, opens the output card of the first tool row that read
    /// README.md (an in-process accessibility press, as a click would), then
    /// captures the finished transcript.
    private func captureFinished(after seconds: TimeInterval, screenshot: String) async -> Bool {
        await sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        var details: [String] = []
        if let chat { details.append("status \(Self.describe(chat.status))") }
        // The run's tool calls are behind their activity line.
        _ = clickAccessibilityButton(labelContaining: "read README.md")
        await settle(seconds: 0.4)
        if clickAccessibilityButton(labelContaining: "Reading README.md") {
            await settle(seconds: 0.5)
            details.append("tool output card opened")
        } else {
            details.append("tool output card NOT opened (row not found through accessibility)")
        }
        _ = note(details.joined(separator: " · "))
        return capture(screenshot)
    }

    /// Changes tab with the first changed file selected, so the diff pane renders.
    private func changesTab(screenshot: String) async -> Bool {
        appState.sidebarItem = .changes
        await settle(seconds: 0.4)
        guard appState.sidebarItem == .changes else { return fail("tab did not switch to changes") }
        if let project = appState.selectedProject {
            if project.gitStatus == nil { await appState.refreshGit(project: project) }
            if let first = project.gitStatus?.files.first {
                appState.selectChange(path: first.path, in: project)
                for _ in 0..<20 where project.changeCards == nil && project.changeCardsError == nil { await settle(seconds: 0.25) }
                _ = note("selected \(first.path) · \(project.changeCards?.count ?? 0) cards\(project.changeCardsError.map { " · error: \($0)" } ?? "")")
            } else {
                _ = note("no changed files")
            }
        }
        await settle(seconds: 0.6)
        return capture(screenshot)
    }

    /// A click anywhere on a row of the changes list selects its file: the
    /// text, the padding round it and the gap beside the checkbox, all under
    /// the row's highlight. The checkbox itself only ticks.
    /// The menus outside the Changes page, and their keys.
    private func menus() async -> Bool {
        guard let project = appState.selectedProject else { return fail("no project") }
        let previous = appState.sidebarItem
        NSApp.activate(ignoringOtherApps: true)
        mainWindow()?.makeKeyAndOrderFront(nil)
        appState.sidebarItem = .chat
        await settle(seconds: 0.6)

        func press(_ code: UInt16, _ characters: String = "") async {
            guard let window = mainWindow() else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
            await settle(seconds: 0.15)
        }
        var failures: [String] = []
        // Esc closes and changes nothing; ↓ and Return choose the next entry.
        let profile = project.info.permissionProfile
        let options = PermissionProfileOption.options(current: profile).map(\.id)
        _ = clickAccessibilityButton(labelContaining: "Permissions ")
        await settle(seconds: 0.3)
        if !MenuPresenter.shared.isOpen { failures.append("the permissions menu did not open") }
        await press(125)
        await press(53, "\u{1B}")
        if MenuPresenter.shared.isOpen { failures.append("Esc left the menu open") }
        if project.info.permissionProfile != profile { failures.append("Esc changed the permissions") }
        _ = clickAccessibilityButton(labelContaining: "Permissions ")
        await settle(seconds: 0.3)
        await press(125)
        await press(36, "\r")
        await settle(seconds: 0.6)
        let expected = options.firstIndex(of: profile).map { options[($0 + 1) % options.count] }
        if project.info.permissionProfile != expected { failures.append("↓ Return chose \(project.info.permissionProfile), not \(expected ?? "?")") }
        await appState.setApprovalMode(profile)

        func look(_ tag: String) async {
            appState.sidebarItem = .chat
            await settle(seconds: 0.5)
            await openMenu("Permissions ", "06f-\(tag)-1-permissions")
            await openMenu("Project \(project.name)", "06f-\(tag)-3-sidebar", right: true)
            appState.sidebarItem = .projects
            await settle(seconds: 0.5)
            await openMenu("Filter:", "06f-\(tag)-4-filter")
            appState.openSettings(.general)
            await settle(seconds: 0.9)
            await openMenu("Default editor", "06f-\(tag)-5-default-editor")
            appState.openSettings(.model)
            await settle(seconds: 0.7)
            await openMenu("Reasoning effort", "06f-\(tag)-6-settings-effort")
        }
        await look("light")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await settle(seconds: 0.6)
        await look("dark")
        appState.preferences.applyAppearance()
        appState.sidebarItem = previous
        return failures.isEmpty ? true : fail(failures.joined(separator: "; "))
    }

    /// The Agent | Editor switch comes back to the screen it left, the pane
    /// button and shortcuts act on the mode's own panes, the account menu
    /// opens, and the top bar fits the smallest window with an approval
    /// waiting. Light and dark.
    private func windowFrame() async -> Bool {
        guard let window = mainWindow() else { return fail("no window") }
        let previous = (item: appState.sidebarItem, inspector: appState.inspectorVisible, frame: window.frame, approval: chat?.pendingApproval)
        defer {
            chat?.pendingApproval = previous.approval
            appState.sidebarItem = previous.item
            appState.inspectorVisible = previous.inspector
            appState.preferences.applyAppearance()
            window.setFrame(previous.frame, display: true)
        }
        appState.sidebarItem = .changes
        appState.inspectorVisible = false
        await settle()
        guard clickAccessibilityButton(labelContaining: "Editor", exact: true) else { return fail("no Editor half on the switch") }
        await settle()
        guard appState.isEditorMode else { return fail("the switch did not open the editor") }
        let chatVisible = appState.editorChatVisible
        guard clickAccessibilityButton(labelContaining: chatVisible ? "Hide chat" : "Show chat") else { return fail("no chat button") }
        await settle()
        guard appState.editorChatVisible != chatVisible, !appState.inspectorVisible else { return fail("the pane button changed the wrong pane (chat \(chatVisible) → \(appState.editorChatVisible), inspector \(appState.inspectorVisible), editor \(appState.isEditorMode))") }
        appState.editorChatVisible = chatVisible
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await settle(seconds: 0.6)
        guard capture("12-editor-dark.png") else { return false }
        guard clickAccessibilityButton(labelContaining: "Agent", exact: true) else { return fail("no Agent half on the switch") }
        await settle(seconds: 0.6)
        guard appState.sidebarItem == .changes else { return fail("Agent went to \(appState.sidebarItem.rawValue), not back to changes") }
        guard capture("12-agent-dark.png") else { return false }
        appState.preferences.applyAppearance()

        guard clickAccessibilityButton(labelContaining: "Account and settings menu") else { return fail("no account menu") }
        await settle(seconds: 0.4)
        guard MenuPresenter.shared.isOpen, MenuPresenter.shared.has(titled: "Welcome screen") else { return fail("the account menu did not open") }
        guard capturePanel("12-account-menu.png") else { return false }
        guard MenuPresenter.shared.choose(titled: "Appearance") else { return fail("no Appearance in the account menu") }
        await settle()
        guard appState.sidebarItem == .account, appState.preferences.settingsTab == SettingsTab.appearance.rawValue else { return fail("the account menu did not open Appearance") }

        if let chat {
            chat.pendingApproval = ApprovalRequest(id: "selftest", tool: "run_command", risk: .execute, summary: "Run cargo test --workspace", details: "", reason: "")
        }
        appState.sidebarItem = .chat
        appState.inspectorVisible = true
        window.setFrame(NSRect(x: previous.frame.minX, y: previous.frame.minY, width: 960, height: 640), display: true)
        await settle(seconds: 0.8)
        return capture("12-narrow.png")
    }

    private func changesRowClicks() async -> Bool {
        guard let project = appState.selectedProject else { return fail("no project") }
        let previous = appState.sidebarItem
        defer { appState.sidebarItem = previous }
        appState.sidebarItem = .changes
        for _ in 0..<40 where project.changeCards == nil { await settle(seconds: 0.1) }
        await settle(seconds: 0.6)
        guard let file = project.gitStatus?.files.first(where: { $0.inIndex && !$0.inWorkingTree }) else { return note("skipped: no ticked file") }
        // The frame is the text's; the row reaches 7 pt above and below it,
        // 10 pt to its right and 36 pt to its left (checkbox included).
        let spots: [(String, (CGRect) -> CGPoint)] = [
            ("text", { CGPoint(x: $0.midX, y: $0.midY) }),
            ("top edge", { CGPoint(x: $0.midX, y: $0.minY - 5) }),
            ("bottom edge", { CGPoint(x: $0.midX, y: $0.maxY + 5) }),
            ("right edge", { CGPoint(x: $0.maxX + 7, y: $0.midY) }),
            ("left edge", { CGPoint(x: $0.minX - 32, y: $0.midY) }),
            ("gap beside the checkbox", { CGPoint(x: $0.minX - 5, y: $0.midY) }),
            ("space under the checkbox", { CGPoint(x: $0.minX - 18, y: $0.maxY + 2) }),
        ]
        var dead: [String] = []
        for (name, spot) in spots {
            appState.selectChange(path: nil, in: project)
            await settle(seconds: 0.2)
            guard clickAccessibilityButton(labelContaining: "\(file.path), ", at: spot) else { return fail("no row for \(file.path)") }
            await settle(seconds: 0.4)
            if project.selectedChangePath != file.path { dead.append(name) }
        }
        guard dead.isEmpty else { return fail("clicking did nothing on: \(dead.joined(separator: ", "))") }
        // Ticking rewrites the index: only on a throwaway repository.
        guard ProcessInfo.processInfo.environment["CTX_AUTOTEST_GIT"] == "1" else { return note("\(spots.count) spots select \(file.path)") }
        appState.selectChange(path: nil, in: project)
        await settle(seconds: 0.2)
        guard clickAccessibilityButton(labelContaining: "\(file.path), ", at: { CGPoint(x: $0.minX - 18, y: $0.minY + 9) }) else { return fail("no row for \(file.path)") }
        await settle(seconds: 0.3)
        await project.includeQueue?.value
        await settle(seconds: 0.5)
        guard project.selectedChangePath == nil else { return fail("the checkbox selected the file as well") }
        guard project.gitStatus?.files.first(where: { $0.path == file.path })?.inIndex == false else { return fail("the checkbox did not untick \(file.path)") }
        return note("\(spots.count) spots select \(file.path); its checkbox only ticks")
    }

    /// The Inspector (`11-*.png`): the Run tab with a run in progress and an
    /// ended one, light and dark, at its default, smallest and largest width,
    /// waiting for approval, failed, on a worktree without changes, with a model
    /// nobody knows, without a chat, without a project and with a local and a
    /// remote backend in trouble; its menus and the backend window; then the
    /// Agents and Browser tabs. The account, the gateway's numbers, the git
    /// states and the sub-agents are samples, held in memory only.
    private func rightSidebar() async -> Bool {
        guard let project = appState.selectedProject else { return fail("no project") }
        await appState.modelsDev.load()
        let gateway = appState.gateway
        let previous = (item: appState.sidebarItem, visible: appState.inspectorVisible, tab: appState.inspectorTab, width: appState.inspectorWidth, session: appState.selectedSessionId)
        let saved = (account: gateway.account, stats: project.models.stats, model: project.info.model, connection: appState.connection, git: project.info.git, gitStatus: project.gitStatus, status: chat?.status, usage: chat?.usage, agents: chat?.liveAgents)
        defer {
            project.info.git = saved.git
            project.gitStatus = saved.gitStatus
            gateway.account = saved.account
            project.models.stats = saved.stats
            project.info.model = saved.model
            appState.connection = saved.connection
            appState.selectedProjectId = project.id
            appState.selectedSessionId = previous.session
            appState.sidebarItem = previous.item
            appState.inspectorTab = previous.tab
            appState.inspectorWidth = previous.width
            appState.inspectorVisible = previous.visible
            appState.preferences.applyAppearance()
            if let chat {
                chat.status = saved.status ?? .idle
                chat.usage = saved.usage
                chat.liveAgents = saved.agents
            }
        }
        func shoot(_ name: String) async -> Bool {
            await settle(seconds: 0.7)
            guard capture("11-\(name).png") else { return false }
            NSApp.appearance = NSAppearance(named: .darkAqua)
            await settle(seconds: 0.5)
            guard capture("11-\(name)-dark.png") else { return false }
            appState.preferences.applyAppearance()
            return true
        }

        if gateway.account == nil {
            gateway.account = GatewayAccount(id: 1, username: "selftest", displayName: "Self Test", email: "selftest@example.com", group: "default", quota: 12_345_000, usedQuota: 4_200_000, requestCount: 1_284, token: nil, billingPreference: nil, subscriptions: nil)
        }
        project.models.stats[saved.model] = ModelStat(savingsPercent: 20, errorRate24h: 0.4, inputPrice: 1.6, outputPrice: 6.4)
        appState.sidebarItem = .chat
        appState.inspectorVisible = true
        appState.inspectorTab = .run
        appState.inspectorWidth = Theme.Metrics.inspectorWidth
        _ = appState.modelInfo(saved.model).map { appState.modelsDev.logo(for: $0.labId) }
        await settle(seconds: 1.5)

        if let chat {
            guard await shoot("run-ended") else { return false }
            chat.status = .running(RunProgress(state: .implementing, step: 3, startedAt: Date().addingTimeInterval(-12)))
            chat.usage = TokenUsage(promptTokens: 3_700, completionTokens: 400, cachedPromptTokens: 1_200, reasoningTokens: nil, source: .reported)
            guard await shoot("run-running") else { return false }
            appState.inspectorWidth = Theme.Metrics.inspectorMinWidth
            guard await shoot("run-narrow") else { return false }
            appState.inspectorWidth = 10_000
            guard await shoot("run-wide") else { return false }
            appState.inspectorWidth = Theme.Metrics.inspectorWidth
            chat.pendingApproval = ApprovalRequest(id: "selftest", tool: "run_command", risk: .execute, summary: "Run cargo test --workspace", details: "", reason: "")
            guard await shoot("run-approval") else { return false }
            chat.pendingApproval = nil
            chat.status = .finished(.failed)
            chat.lastError = "The endpoint answered 429: too many requests."
            guard await shoot("run-failed") else { return false }
            chat.lastError = nil
            chat.status = saved.status ?? .idle
            chat.usage = saved.usage
        }

        // A clean worktree with commits to push and to pull.
        project.info.git = GitInfo(branch: "ctx/rate-limits", head: nil, dirtyFiles: 0, worktree: WorktreeInfo(parentRoot: "/tmp/parent", managed: true))
        project.gitStatus = GitStatus(branch: "ctx/rate-limits", head: nil, upstream: "origin/ctx/rate-limits", ahead: 2, behind: 1, remotes: [GitRemote(name: "origin", url: "")], files: [])
        guard await shoot("run-worktree-clean") else { return false }
        for (label, entry) in [("Model options", "Copy model ID"), ("Context options", "Compact conversation"), ("Changes options", "Push…")] {
            guard clickAccessibilityButton(labelContaining: label) else { return fail("no “\(label)” button") }
            await settle(seconds: 0.4)
            guard MenuPresenter.shared.isOpen else { return fail("“\(label)” opened no menu") }
            guard MenuPresenter.shared.has(titled: entry) else { return fail("“\(label)” has no “\(entry)”") }
            MenuPresenter.shared.close()
            await settle(seconds: 0.2)
        }
        project.info.git = saved.git
        project.gitStatus = saved.gitStatus

        project.info.model = "house-model-7b"
        guard await shoot("run-unknown-model") else { return false }
        project.info.model = saved.model
        // The gateway's list on its way: the rows it fills keep their place.
        let catalog = (loading: project.models.loading, lastLoaded: project.models.lastLoaded, stats: project.models.stats)
        project.models.stats = [:]
        project.models.lastLoaded = nil
        project.models.loading = true
        let config = appState.config
        defer { appState.config = config }
        appState.config?.model.credential = GatewayState.credentialName
        guard await shoot("run-loading") else { return false }
        (project.models.loading, project.models.lastLoaded, project.models.stats) = catalog
        appState.config = config
        appState.selectedSessionId = nil
        guard await shoot("run-no-chat") else { return false }
        appState.connection = .failed(.exited(code: 101, tail: "thread 'main' panicked at crates/cli/src/serve.rs:88"))
        guard await shoot("run-backend-failed") else { return false }
        appState.connection = .connecting
        guard await shoot("run-backend-starting") else { return false }
        appState.connection = saved.connection

        // A project on a host: the same project once more, never contacted.
        let host = SSHHost(name: "build-box", address: "build-box.test")
        let remote = RemoteConnection(host: host)
        var info = project.info
        info.projectId = "selftest-remote"
        let hosted = ProjectState(info: info, models: project.models, backend: remote.client, host: host)
        appState.remotes[host.id] = remote
        appState.projects.append(hosted)
        appState.selectedProjectId = hosted.id
        defer {
            appState.projects.removeAll { $0.id == hosted.id }
            appState.remotes[host.id] = nil
        }
        guard await shoot("run-remote-disconnected") else { return false }
        if var result = appState.config {
            result.ctxVersion = "0.0.1"
            result.mock = false
            remote.state = .ready(result)
            guard await shoot("run-remote-outdated") else { return false }
        }
        remote.needsCtx = true
        remote.hint = "ctx is not installed on the host, or not on the PATH of its login shell."
        remote.state = .failed(.exited(code: 127, tail: "sh: ctx: command not found"))
        guard await shoot("run-remote-failed") else { return false }
        appState.selectedProjectId = nil
        guard await shoot("run-no-project") else { return false }
        appState.selectedProjectId = project.id
        appState.selectedSessionId = previous.session

        appState.inspectorTab = .agents
        guard await shoot("agents-empty") else { return false }
        if let chat {
            var explorer = AgentRun(id: "selftest-1", agentTaskId: "t1", name: "auth-explorer", mode: .explore, objective: "Find where sessions are created and how the login flow validates tokens.")
            explorer.startedAt = Date().addingTimeInterval(-24)
            var read = ToolCallItem(callId: "selftest-call-0", name: "read_file", arguments: .object(["path": .string("services/api/app.py")]))
            read.status = .succeeded
            read.summary = "read 120 lines"
            read.durationMs = 4
            var search = ToolCallItem(callId: "selftest-call-1", name: "search_code", arguments: .object(["query": .string("def login")]))
            search.status = .running
            explorer.calls = [read, search]
            var writer = AgentRun(id: "selftest-2", agentTaskId: "t2", name: "api-implementer", mode: .implement, objective: "Add the /sessions endpoint.")
            writer.startedAt = Date().addingTimeInterval(-62)
            writer.endedAt = Date()
            writer.status = .finished(.completed)
            var group = AgentGroup(startedAt: Date().addingTimeInterval(-62))
            group.agents = [explorer, writer]
            chat.liveAgents = group
            chat.inspectedAgentId = explorer.id
            guard await shoot("agents") else { return false }
            chat.inspectedAgentId = nil
        }
        appState.inspectorTab = .browser
        guard await shoot("browser") else { return false }
        guard captureSheet(BackendSheet(), "11-backend-details.png") else { return false }

        // The menu opens the same window, and Done closes it.
        appState.inspectorTab = .run
        await settle(seconds: 0.6)
        guard clickAccessibilityButton(labelContaining: "Model options") else { return fail("no “Model options” button") }
        await settle(seconds: 0.4)
        guard MenuPresenter.shared.choose(titled: "Backend details…") else { return fail("no “Backend details…” entry") }
        await settle(seconds: 0.8)
        guard mainWindow()?.attachedSheet != nil else { return fail("the backend window did not open") }
        guard clickAccessibilityButton(labelContaining: "Done", exact: true) else { return fail("no Done button") }
        await settle(seconds: 0.8)
        return mainWindow()?.attachedSheet == nil ? true : fail("the backend window did not close")
    }

    // MARK: Home, model picker and effort

    private static func pickerPanel() -> NSPanel? {
        NSApp.windows.first { $0 is NSPanel && $0.isVisible && $0.title == "Models" } as? NSPanel
    }

    private func openPicker() async -> NSPanel? {
        appState.modelPickerVisible = true
        await settle(seconds: 0.6)
        return Self.pickerPanel()
    }

    /// Key presses handed to one window of this process.
    private func press(_ text: String, into window: NSWindow, code: UInt16 = 0) {
        for character in text.map(String.init) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: code) {
                    window.sendEvent(event)
                }
            }
        }
    }

    private func setAppearance(dark: Bool) async {
        if dark { NSApp.appearance = NSAppearance(named: .darkAqua) } else { appState.preferences.applyAppearance() }
        await settle(seconds: 0.6)
    }

    /// The home screen in the dark, in the smallest window, while indexing
    /// and after that failed, on Bypass, and as the editor's side pane.
    private func homeLook() async -> Bool {
        guard let project = appState.selectedProject, let window = mainWindow() else { return fail("no project") }
        appState.newChat()
        await settle()
        let frame = window.frame
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - 900, width: 1440, height: 900), display: true)
        await settle(seconds: 0.8)
        guard capture("05c-1-home.png"), await openPicker() != nil, capture("05c-2-home-picker.png") else { return fail("no picker on the home screen") }
        appState.modelPickerVisible = false
        guard await startersLoading(project, "05c-8-loading") else { return false }
        // A click anywhere above the buttons has to land in the text.
        func textView(in view: NSView) -> NSTextView? {
            (view as? NSTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        guard let input = window.contentView.flatMap({ textView(in: $0) }), let clip = input.enclosingScrollView?.contentView else { return fail("no input on the home screen") }
        guard input.frame.height >= clip.bounds.height - 1 else { return fail("the input's text is \(input.frame.height) pt high in \(clip.bounds.height)") }
        await setAppearance(dark: true)
        guard capture("05c-3-home-dark.png") else { return false }
        await setAppearance(dark: false)
        guard await permissionsMenu("05c-7-permissions.png"), await longModelList(project) else { return false }

        let (profile, ready, progress) = (project.info.permissionProfile, project.lastIndexReady, project.indexProgress)
        project.indexProgress = IndexProgress(projectId: project.id, done: 120, total: 310)
        project.info.permissionProfile = PermissionProfileOption.bypass.id
        window.setFrame(NSRect(x: frame.minX, y: frame.maxY - 640, width: 960, height: 640), display: true)
        await settle(seconds: 0.8)
        guard capture("05c-4-home-narrow.png") else { return false }
        (project.info.permissionProfile, project.indexProgress) = (profile, progress)
        window.setFrame(frame, display: true)
        await settle(seconds: 0.6)

        guard captureSheet(EmptyChatView(project: project).environment(\.isCompactChat, true).frame(width: 368, height: 700), "05c-5-home-compact.png") else { return false }
        if let chat {
            // The longest name there is, and the index broken.
            let model = project.info.model
            project.info.model = "a-remarkably-long-model-name-from-somewhere-else"
            project.lastIndexReady = IndexReady(projectId: project.id, generation: 0, filesIndexed: 0, filesRemoved: 0, filesUnchanged: 0, durationMs: 0, rebuilt: false, error: "disk full")
            guard captureSheet(ComposerView(chat: chat).environment(\.isCompactChat, true).padding(16).frame(width: 368).background(Theme.canvas), "05c-6-chat-compact.png") else { return false }
            project.info.model = model
        }
        project.lastIndexReady = ready
        return true
    }

    /// The home screen while its suggestions load, wide and in the editor's
    /// narrow chat: the placeholders have to be as tall as the cards.
    private func startersLoading(_ project: ProjectState, _ name: String) async -> Bool {
        let (starters, loading) = (project.starters, project.startersLoading)
        defer { (project.starters, project.startersLoading) = (starters, loading) }
        func compact(_ name: String) -> Bool {
            captureSheet(EmptyChatView(project: project).environment(\.isCompactChat, true).frame(width: 368, height: 700), name)
        }
        project.starters = StarterSuggestion.fallback(for: project.info)
        await settle(seconds: 0.5)
        guard capture("\(name)-done.png"), compact("\(name)-compact-done.png") else { return false }
        (project.starters, project.startersLoading) = (nil, true)
        await settle(seconds: 0.5)
        guard capture("\(name).png"), compact("\(name)-compact.png"), let content = mainWindow()?.contentView else { return false }
        let size = NSSize(width: content.bounds.width - Theme.Metrics.sidebarWidth, height: content.bounds.height - 51)
        return captureSheet(EmptyChatSkeleton().frame(width: size.width, height: size.height), "\(name)-project.png")
    }

    /// The project and branch under the composer: their menus on the home
    /// screen, in a chat, in the editor and in the dark; choosing a project takes the
    /// draft along, choosing a branch switches. Makes a branch, so it needs a
    /// throwaway repository, with another one named "colleague" beside it.
    private func stripMenus() async -> Bool {
        guard ProcessInfo.processInfo.environment["CTX_AUTOTEST_GIT"] == "1" else { return note("skipped: needs CTX_AUTOTEST_GIT=1 and a throwaway repository") }
        guard let project = appState.selectedProject, let branch = project.branch else { return fail("no project on a branch") }
        let url = project.rootURL.deletingLastPathComponent().appendingPathComponent("colleague")
        guard let other = await appState.openProject(url: url, select: false, restoreSession: false) else { return fail("could not open \(url.path)") }
        let chat = appState.selectedSessionId
        var failures: [String] = []
        func strip(_ project: ProjectState) -> String { "Working in \(project.name)" }
        func onBranch(_ name: String) -> String { "On \(name), switch" }

        let recents = ProjectMenu.entries(project: project, isHome: true, appState: appState).drop { $0.title != "Recent" }.map(\.title)
        if recents.contains(project.name) || recents.contains(other.name) { failures.append("an open project is listed as recent") }
        // A right-click belongs to the row under the pointer, not to its neighbour.
        for row in [project, other] {
            func pins() -> [Bool] { [project, other].map { appState.recents.item(for: RecentProjectStore.standardize($0.root))?.pinned == true } }
            let before = pins()
            await openMenu("Project \(row.name)", nil, right: true, choose: "Pin")
            if zip([project, other], zip(before, pins())).contains(where: { ($0.id == row.id) != ($1.0 != $1.1) }) { failures.append("right-click on \(row.name) pinned something else") }
            for (project, change) in zip([project, other], zip(before, pins())) where change.0 != change.1 { appState.recents.togglePin(path: project.root) }
        }
        appState.newChat()
        appState.pendingDraft[project.id] = "Add a health check"
        await settle(seconds: 0.8)
        await openMenu(onBranch(branch), "05e-1-home-branch")
        await openMenu(strip(project), "05e-2-home-project", choose: other.name)
        await settle(seconds: 0.6)
        if appState.selectedProjectId != other.id { failures.append("choosing \(other.name) did not switch to it") }
        if appState.pendingDraft[other.id] != "Add a health check" || appState.pendingDraft[project.id] != nil { failures.append("the draft did not come along") }
        await openMenu(strip(other), nil, choose: project.name)
        await settle(seconds: 0.6)
        if appState.selectedProjectId != project.id { failures.append("could not switch back") }
        appState.pendingDraft[project.id] = nil

        await openMenu(onBranch(branch), nil, choose: "New branch…")
        await settle(seconds: 0.6)
        if mainWindow()?.attachedSheet != nil {
            await shoot("05e-3-new-branch")
            _ = clickAccessibilityButton(labelContaining: "Cancel")
        } else { failures.append("“New branch…” opened no window") }
        await settle(seconds: 0.6)
        await appState.checkout("strip-test", create: true, in: project)
        await settle(seconds: 0.5)
        await openMenu(onBranch("strip-test"), "05e-4-switched", choose: branch)
        for _ in 0..<20 where project.branch != branch { await settle(seconds: 0.1) }
        if project.branch != branch { failures.append("still on \(project.branch ?? "no branch")") }

        if let chat {
            await appState.select(session: chat)
            await settle(seconds: 0.6)
            await openMenu(strip(project), "05e-5-chat-project")
            await openMenu(onBranch(branch), "05e-6-chat-branch")
            let running = project.runningSessionIds
            project.runningSessionIds = [chat]
            await settle(seconds: 0.3)
            await openMenu(onBranch(branch), "05e-7-running", choose: "strip-test")
            await settle(seconds: 0.5)
            project.runningSessionIds = running
            if project.branch != branch { failures.append("switched branches under a running agent") }
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        appState.sidebarItem = .editor
        await settle(seconds: 0.8)
        await openMenu(onBranch(branch), "05e-8-editor-dark")
        appState.preferences.applyAppearance()
        appState.sidebarItem = .chat
        return failures.isEmpty ? true : fail(failures.joined(separator: "; "))
    }

    /// The Ask / Auto / Bypass menu, opened where the strip has it (a click
    /// would need the app in front).
    private func permissionsMenu(_ name: String) async -> Bool {
        guard let content = mainWindow()?.contentView else { return fail("no window") }
        let anchor = NSView(frame: NSRect(x: content.bounds.midX + 440, y: content.bounds.midY, width: 60, height: 24))
        content.addSubview(anchor)
        defer { anchor.removeFromSuperview() }
        MenuPresenter.shared.open(PermissionProfileOption.menu(appState: appState), from: anchor, alignment: .trailing, width: 300)
        defer { MenuPresenter.shared.close() }
        await settle(seconds: 0.3)
        return MenuPresenter.shared.isOpen ? capture(name) : fail("the permissions menu did not open")
    }

    /// The picker with more models than fit, in provider groups.
    private func longModelList(_ project: ProjectState) async -> Bool {
        let (models, model) = (project.models.models, project.info.model)
        defer { (project.models.models, project.info.model) = (models, model) }
        project.models.models = ["claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5", "claude-fable-5-2", "gpt-5", "gpt-5-mini", "gpt-4.1", "o3", "gemini-2.5-pro", "gemini-2.5-flash", "deepseek-chat", "deepseek-reasoner", "qwen3-coder", "grok-4"]
        project.info.model = "claude-opus-5-6"
        guard await openPicker() != nil, capture("05c-8-many-models.png") else { return fail("no picker") }
        appState.modelPickerVisible = false
        await settle(seconds: 0.2)
        return true
    }

    /// The mouse pressed at `from`, moved to `to` in steps, and let go
    /// (window coordinates). SwiftUI ignores drags in a background app, so
    /// callers check `NSApp.isActive` first.
    private func drag(from: NSPoint, to: NSPoint, in window: NSWindow, beforeRelease: (() async -> Void)? = nil) async {
        func send(_ type: NSEvent.EventType, _ point: NSPoint) {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            // Through the queue, as from the mouse: SwiftUI's drags miss events sent to the window.
            NSApp.postEvent(event, atStart: false)
        }
        send(.leftMouseDown, from)
        for step in 1...8 {
            await settle(seconds: 0.02)
            let part = CGFloat(step) / 8
            send(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * part, y: from.y + (to.y - from.y) * part))
        }
        await settle(seconds: 0.05)
        await beforeRelease?()
        send(.leftMouseUp, to)
    }

    /// Rows of the left sidebar dragged to another place with the mouse: a
    /// chat and a project take the place they are dropped at, neither drag
    /// counts as a click, and a click still does.
    private func sidebarReorder() async -> Bool {
        guard let project = appState.selectedProject, let window = mainWindow(), let content = window.contentView else { return fail("no project") }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(seconds: 0.4)
        guard NSApp.isActive else { return note("skipped: the app is not in front") }
        let previous = (sessions: project.sessions, session: appState.selectedSessionId, item: appState.sidebarItem)
        let pins = (1...3).map { "/tmp/ctx-reorder-\($0)" }
        defer {
            project.sessions = previous.sessions
            appState.selectedSessionId = previous.session
            appState.sidebarItem = previous.item
            appState.preferences.chatOrder[project.key] = nil
            appState.preferences.projectOrder = [:]
            for pin in pins { appState.recents.remove(path: pin) }
        }
        for pin in pins {
            appState.recents.touch(path: pin, name: (pin as NSString).lastPathComponent)
            appState.recents.setPinned(true, path: pin)
        }
        let format = ISO8601DateFormatter()
        project.sessions = (1...20).map { index in
            let stamp = format.string(from: Date().addingTimeInterval(-60 * Double(index)))
            return SessionSummary(id: "r\(index)", model: "m", mode: "desktop", title: "Chat \(index)", createdAt: stamp, updatedAt: stamp, activeTaskId: nil, taskCount: 1, lastStatus: nil)
        }
        appState.sidebarItem = .chat
        appState.selectedSessionId = nil
        await settle(seconds: 0.5)

        // The top bar, the three navigation rows and the section header lie above the rows.
        let entries = appState.sidebarProjects(on: nil)
        let step: CGFloat = SidebarFold.rowHeight + ReorderDrag.spacing
        let projectsTop: CGFloat = 52 + 10 + 3 * step - 1 + 43
        let chatsTop = projectsTop + step * CGFloat(entries.count) + 43
        func point(_ top: CGFloat, _ row: Int) -> NSPoint {
            NSPoint(x: 90, y: content.bounds.height - (top + step * CGFloat(row) + 16))
        }

        let chats = appState.sidebarChats(of: project).map(\.id)
        await drag(from: point(chatsTop, 0), to: point(chatsTop, 3), in: window) { _ = self.capture("11b-1-chat-in-hand.png") }
        await settle(seconds: 0.6)
        var expected = SidebarOrder.moved(chats, key: chats[0], to: 3)
        guard appState.sidebarChats(of: project).map(\.id) == expected else { return fail("chat dragged down: \(appState.sidebarChats(of: project).prefix(6).map(\.id))") }
        guard appState.selectedSessionId == nil else { return fail("dragging a chat opened it") }

        await drag(from: point(chatsTop, 4), to: point(chatsTop, 1), in: window)
        await settle(seconds: 0.6)
        expected = SidebarOrder.moved(expected, key: expected[4], to: 1)
        guard appState.sidebarChats(of: project).map(\.id) == expected else { return fail("chat dragged up: \(appState.sidebarChats(of: project).prefix(6).map(\.id))") }

        let last = entries.count - 1
        await drag(from: point(projectsTop, last), to: point(projectsTop, 0), in: window) { _ = self.capture("11b-2-project-in-hand.png") }
        await settle(seconds: 0.6)
        guard appState.sidebarProjects(on: nil).map(\.id) == SidebarOrder.moved(entries.map(\.id), key: entries[last].id, to: 0) else { return fail("project order: \(appState.sidebarProjects(on: nil).map(\.id))") }
        guard appState.selectedProjectId == project.id, appState.openingProjectPaths.isEmpty else { return fail("dragging a project opened it") }

        // A chat started since is on top; one from below the fold comes back there when used.
        project.sessions.insert(SessionSummary(id: "new", model: "m", mode: "desktop", title: "New", createdAt: format.string(from: Date()), updatedAt: format.string(from: Date()), activeTaskId: nil, taskCount: 0, lastStatus: nil), at: 0)
        guard appState.sidebarChats(of: project).map(\.id) == ["new"] + expected else { return fail("a new chat is not on top") }
        appState.preferences.surfaceChat(expected[15], project: project.key)
        guard appState.sidebarChats(of: project).prefix(2).contains(where: { $0.id == expected[15] }) else { return fail("a used chat stayed below the fold") }
        project.sessions.removeFirst()
        appState.preferences.chatOrder[project.key] = expected
        await settle(seconds: 0.4)

        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point(chatsTop, 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) { NSApp.postEvent(event, atStart: false) }
        }
        await settle(seconds: 0.5)
        guard appState.selectedSessionId == expected[2] else { return fail("a click opened \(appState.selectedSessionId ?? "nothing"), not \(expected[2])") }
        return capture("11b-3-reordered.png")
    }

    /// The effort slider: its arrow keys, the mouse, Ultra and Auto, light and dark.
    /// The choices are saved in the self-test's own data folder.
    private func effortLook() async -> Bool {
        guard let project = appState.selectedProject else { return fail("no project") }
        func saved() -> String { appState.config?.model.reasoningEffort ?? "" }
        let (model, before) = (project.info.model, saved())
        // A model models.dev does not know has Low, Medium and High, with Ultra.
        do { _ = try await appState.switchModel("mock-model") } catch { return fail("could not switch the model: \(error.localizedDescription)") }
        defer { Task { _ = try? await self.appState.switchModel(model) } }
        guard let panel = await openPicker() else { return fail("the model picker did not open") }
        defer { appState.modelPickerVisible = false }
        let stops = EffortLevel.stops(for: appState.modelInfo(project.info.model)?.effortLevels, current: before)

        press("\t", into: panel, code: 48)
        await settle(seconds: 0.2)
        press("\u{F72B}", into: panel, code: 119) // End
        await settle(seconds: 1)
        guard saved() == "ultra" else { return fail("End did not choose Ultra: “\(saved())” (focus: \(String(describing: panel.firstResponder)))") }
        guard capture("05d-1-ultra.png") else { return false }
        for _ in 1..<stops.count { press("\u{F702}", into: panel, code: 123) } // ←
        await settle(seconds: 0.1)
        guard saved() == "ultra" else { return fail("saved while the keys were still going") }
        await settle(seconds: 1)
        guard saved() == stops.first?.value else { return fail("← went to “\(saved())”, not \(stops.first?.value ?? "?")") }
        press("\u{F703}", into: panel, code: 124) // →
        await settle(seconds: 1)
        guard capture("05d-2-second.png") else { return false }
        press(" ", into: panel, code: 49)
        await settle(seconds: 0.6)
        guard saved().isEmpty, capture("05d-3-auto.png") else { return fail("Space did not switch to Auto: “\(saved())”") }
        press(" ", into: panel, code: 49)
        await settle(seconds: 0.6)
        guard saved() == stops[1].value else { return fail("leaving Auto chose “\(saved())”, not \(stops[1].value)") }

        // Dragged from its first dot to the last, then clicked on the first.
        if NSApp.isActive {
            // The slider has the keyboard here, and its key view its frame.
            guard let bar = panel.firstResponder as? NSView else { return fail("the slider lost the keyboard") }
            let frame = bar.convert(bar.bounds, to: nil)
            let (first, last) = (NSPoint(x: frame.minX + 12, y: frame.midY), NSPoint(x: frame.maxX - 12, y: frame.midY))
            await drag(from: first, to: last, in: panel)
            await settle(seconds: 0.6)
            guard saved() == "ultra" else { return fail("dragging \(first) to \(last) in \(panel.frame.size) chose “\(saved())”") }
            await drag(from: first, to: first, in: panel)
            await settle(seconds: 0.6)
            guard saved() == stops[0].value else { return fail("clicking the first dot chose “\(saved())”") }
        } else { log("slider drag skipped: the app is in the background") }

        press("\t", into: panel, code: 48)
        await settle(seconds: 0.2)
        guard panel.firstResponder is NSTextView else { return fail("Tab did not go back to the search field (\(String(describing: panel.firstResponder)))") }

        appState.modelPickerVisible = false
        await setAppearance(dark: true)
        guard await openPicker() != nil, capture("05d-4-dark.png") else { return fail("the picker did not open in the dark") }
        appState.modelPickerVisible = false
        await setAppearance(dark: false)
        return note("\(stops.map(\.title).joined(separator: ", ")); arrow keys save once")
    }

    /// The marks beside the lines that differ from the last commit: as the
    /// file opens, while typing, from their menu, and after a commit. Needs
    /// `path` changed in the working tree of a throwaway repository, as it
    /// writes files and commits.
    private func changeMarks(_ path: String) async -> Bool {
        guard ProcessInfo.processInfo.environment["CTX_AUTOTEST_GIT"] == "1" else { return note("skipped: needs CTX_AUTOTEST_GIT=1 and a throwaway repository") }
        guard let project = appState.selectedProject else { return fail("no project") }
        let previous = appState.sidebarItem
        defer { appState.sidebarItem = previous }
        appState.openInEditor(path: path, line: 1, in: project)
        var gutter: EditorGutter? { findableTextView()?.enclosingScrollView?.verticalRulerView as? EditorGutter }
        var marks: [String] { gutter?.changes.map(\.summary) ?? [] }
        func wait(_ seconds: Double = 5, for condition: () -> Bool) async -> Bool {
            for _ in 0..<Int(seconds / 0.1) where !condition() { await settle(seconds: 0.1) }
            return condition()
        }
        guard await wait(for: { !marks.isEmpty }) else { return fail("no marks in \(path)") }
        let opened = marks
        log("marks: opened with \(opened)")
        guard let textView = findableTextView() as? CodeTextView, let gutter else { return fail("no editor") }
        guard abs((textView.enclosingScrollView?.contentView.bounds.origin.x ?? 0) + (textView.enclosingScrollView?.contentView.contentInsets.left ?? 0)) <= 0.5 else { return fail("scrolled sideways") }
        await settle(seconds: 0.6)
        guard capture("06g-1-opened.png") else { return false }

        // Lines typed at the top, a changed one, and three taken out.
        func start(_ line: Int) -> Int { gutter.characterIndex(ofLine: line) }
        textView.insertText("# typed\n# typed again\n", replacementRange: NSRange(location: 0, length: 0))
        textView.insertText("  # edited", replacementRange: NSRange(location: start(10) - 1, length: 0))
        textView.insertText("", replacementRange: NSRange(location: start(14), length: start(17) - start(14)))
        textView.setSelectedRange(NSRange(location: start(10) + 4, length: 0))
        guard await wait(for: { marks.contains("Added lines 1–2") && marks.contains { $0.contains("deleted after line 14") } }) else { return fail("marks after typing: \(marks)") }
        let typed = marks
        log("marks: typed gives \(typed)")
        await settle(seconds: 0.4)
        guard capture("06g-2-typed.png") else { return false }
        for change in gutter.changes where gutter.view(gutter, stringForToolTip: 0, point: .zero, userData: nil).isEmpty { log("marks: tooltip “\(gutter.describe?(change).replacingOccurrences(of: "\n", with: " ⏎ ") ?? "")”") }

        // Undo each from its menu; ⌘Z brings the text back.
        let changed = textView.string
        guard clickAccessibilityButton(labelContaining: "deleted after line 14") else { return fail("no button for the deleted lines") }
        await settle(seconds: 0.4)
        guard MenuPresenter.shared.isOpen else { return fail("a click on a mark opened no menu") }
        _ = capture("06g-3-menu.png")
        guard MenuPresenter.shared.choose(titled: "Undo this change") else { return fail("no Undo this change") }
        await settle(seconds: 0.4)
        guard !marks.contains(where: { $0.contains("deleted after line 14") }), textView.string != changed else { return fail("undo left \(marks)") }
        textView.undoManager?.undo()
        guard await wait(for: { marks == typed }), textView.string == changed else { return fail("⌘Z left \(marks), expected \(typed)") }
        guard clickAccessibilityButton(labelContaining: "Added lines 1–2"), await wait(1, for: { MenuPresenter.shared.isOpen }), MenuPresenter.shared.choose(titled: "Go to next change") else { return fail("no menu on the added lines") }
        await settle(seconds: 0.3)
        let target = gutter.changes.count > 1 ? gutter.changes[1].lines.lowerBound + 1 : 0
        guard gutter.position(ofCharacter: textView.selectedRange().location).line == target else { return fail("next change went to line \(gutter.position(ofCharacter: textView.selectedRange().location).line), not \(target)") }

        // Every change undone is the committed text.
        while let first = gutter.changes.first {
            let count = gutter.changes.count
            gutter.onMarkClick?(first, NSPoint(x: gutter.bounds.midX, y: 40))
            await settle(seconds: 0.05)
            guard MenuPresenter.shared.choose(titled: "Undo this change") else { return fail("no menu for \(first.summary)") }
            await settle(seconds: 0.05)
            guard gutter.changes.count < count else { return fail("undoing \(first.summary) left \(marks)") }
        }
        func git(_ arguments: String...) -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", project.root, "-c", "user.name=Test", "-c", "user.email=test@example.com"] + arguments
            process.standardOutput = pipe
            try? process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }
        guard textView.string == git("show", "HEAD:\(path)") else { return fail("undoing everything did not give the committed text") }
        while textView.undoManager?.canUndo == true { textView.undoManager?.undo() }
        guard await wait(for: { marks == opened }) else { return fail("undoing it all left \(marks), opened with \(opened)") }

        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let second = gutter.changes.first(where: { $0.lines.lowerBound > 20 }) { appState.openInEditor(path: path, line: second.lines.lowerBound + 3, in: project) }
        await settle(seconds: 0.8)
        _ = capture("06g-4-dark.png")
        appState.preferences.applyAppearance()
        await settle(seconds: 0.6)
        _ = capture("06g-5-light.png")

        // The completion popup, its names under the word being typed.
        textView.setSelectedRange(NSRange(location: start(12), length: 0))
        for character in "help" { textView.insertText(String(character), replacementRange: textView.selectedRange()) }
        await settle(seconds: 0.8)
        _ = capture("06g-7-completion.png")
        textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        while textView.undoManager?.canUndo == true { textView.undoManager?.undo() }

        // Scrolled sideways the text goes under the gutter, not over it.
        if let clip = textView.enclosingScrollView?.contentView {
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.insertText(String(repeating: "long ", count: 80) + "\n", replacementRange: NSRange(location: 0, length: 0))
            await settle(seconds: 0.3)
            clip.scroll(to: NSPoint(x: 60, y: clip.bounds.origin.y))
            await settle(seconds: 0.4)
            _ = capture("06g-8-sideways.png")
            while textView.undoManager?.canUndo == true { textView.undoManager?.undo() }
            clip.scroll(to: NSPoint(x: -clip.contentInsets.left, y: clip.bounds.origin.y))
        }

        // The agent edits the file on disk: the text and its marks follow.
        let file = project.root + "/" + path
        try? ("# from the agent\n" + textView.string).write(toFile: file, atomically: true, encoding: .utf8)
        await appState.refreshGit(project: project)
        guard await wait(for: { marks.count == opened.count + 1 && marks.contains("Added line 1") }) else { return fail("after an edit on disk: \(marks)") }

        // A commit takes the marks away; a file git does not know has none.
        // The app's own `git status` holds the index lock for a moment, and
        // a commit does not wait for it.
        let head = git("rev-parse", "HEAD")
        var tries = 0
        while git("rev-parse", "HEAD") == head, tries < 20 {
            tries += 1
            _ = git("commit", "-qm", "all of it", "--", path)
            await settle(seconds: 0.1)
        }
        log("marks: committed at try \(tries)")
        guard git("rev-parse", "HEAD") != head else { return fail("the commit did not go through") }
        await appState.refreshGit(project: project)
        guard await wait(for: { marks.isEmpty }) else { return fail("after a commit: \(marks)") }
        try? "one\ntwo\n".write(toFile: project.root + "/untracked.txt", atomically: true, encoding: .utf8)
        await appState.refreshGit(project: project)
        appState.openInEditor(path: "untracked.txt", line: 1, in: project)
        guard await wait(for: { self.findableTextView()?.string.hasPrefix("one") == true }) else { return fail("untracked.txt did not open") }
        findableTextView()?.insertText("zero\n", replacementRange: NSRange(location: 0, length: 0))
        await settle(seconds: 0.8)
        guard marks.isEmpty else { return fail("an untracked file has marks: \(marks)") }
        _ = capture("06g-6-untracked.png")

        // Nor has an ignored one, which git does not mention at all.
        try? "untracked-ignored.txt\n".write(toFile: project.root + "/.git/info/exclude", atomically: true, encoding: .utf8)
        try? "one\ntwo\n".write(toFile: project.root + "/untracked-ignored.txt", atomically: true, encoding: .utf8)
        appState.openInEditor(path: "untracked-ignored.txt", line: 1, in: project)
        guard await wait(for: { appState.editor(for: project).selected?.loading == false && (self.findableTextView()?.string.hasPrefix("one") == true) }) else { return fail("the ignored file did not open") }
        await settle(seconds: 0.6)
        findableTextView()?.insertText("zero\n", replacementRange: NSRange(location: 0, length: 0))
        await settle(seconds: 0.4)
        if let document = appState.editor(for: project).selected { await appState.save(document, in: project) }
        guard await wait(for: { marks.isEmpty }) else { return fail("an ignored file has marks: \(marks)") }
        for document in appState.editor(for: project).documents { document.isDirty = false }
        return note("opened with \(opened.count) marks")
    }

    /// The chat with sample data (`ChatPreviewData`): what a mock run does not
    /// produce, light and dark, in the window and at the editor's width.
    private func chatStates() async -> Bool {
        guard let chat = appState.selectedChat, let project = appState.selectedProject else { return fail("no chat") }
        appState.sidebarItem = .chat
        let previous = (transcript: chat.transcript, status: chat.status, look: NSApp.appearance)
        chat.requestedModel = project.info.model
        for (look, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
            NSApp.appearance = NSAppearance(named: look)
            for sample in ChatPreviewData.Sample.allCases {
                ChatPreviewData.fill(chat, with: sample)
                await settle(seconds: 0.7)
                guard capture("04b-chat-\(sample)\(suffix).png") else { return false }
                guard await captureChat(chat, "04b-narrow-\(sample)\(suffix).png", look: look, height: sample == .troubles ? 1900 : 860) else { return false }
                if sample == .answer {
                    for label in ["Thought for 4s", "Edited 3 files"] {
                        guard clickAccessibilityButton(labelContaining: label) else { return fail("no activity line “\(label)”") }
                        await settle(seconds: 0.4)
                    }
                    guard capture("04b-chat-expanded\(suffix).png") else { return false }
                }
                if sample == .troubles {
                    chat.editingTurnId = chat.transcript.items[0].id
                    chat.editingText = "The server drops connections under load."
                    let drawn = await captureChat(chat, "04b-chat-edit\(suffix).png", look: look, height: 1900, narrow: false)
                    chat.editingTurnId = nil
                    guard drawn else { return false }
                    // Scrolled up, with the find bar.
                    NotificationCenter.default.post(name: ChatView.findNotification, object: nil)
                    await settle(seconds: 0.4)
                    if let scroll = transcriptScrollView() {
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
                        scroll.reflectScrolledClipView(scroll.contentView)
                    }
                    await settle(seconds: 0.5)
                    guard capture("04b-chat-find\(suffix).png") else { return false }
                    _ = clickAccessibilityButton(labelContaining: "Close find")
                }
            }
        }
        NSApp.appearance = previous.look
        appState.preferences.applyAppearance()
        ChatPreviewData.fill(chat, with: .answer)
        chat.liveTools = nil
        let jumps = await liveHeights(chat)
        chat.transcript = previous.transcript
        chat.status = previous.status
        guard jumps.isEmpty else { return fail("the chat shrank during a run: \(jumps.joined(separator: "; "))") }
        return note("\(ChatPreviewData.Sample.allCases.count) samples, light and dark, wide and narrow; a live run only grows")
    }

    /// The composer floats over the transcript: at the end the content
    /// rests above it (also after the draft grows), scrolled up the text
    /// goes on behind it, "Jump to latest" comes back, and the wheel over
    /// the transcript stops following while over the draft it does not.
    private func floatingComposer() async -> Bool {
        guard let chat = appState.selectedChat, let window = mainWindow() else { return fail("no chat") }
        appState.sidebarItem = .chat
        let previous = (transcript: chat.transcript, status: chat.status, draft: chat.draft, look: NSApp.appearance)
        defer {
            chat.transcript = previous.transcript
            chat.status = previous.status
            chat.draft = previous.draft
            NSApp.appearance = previous.look
            appState.preferences.applyAppearance()
        }
        func fromEnd() -> CGFloat {
            guard let scroll = transcriptScrollView(), let document = scroll.documentView else { return -1 }
            return (document.frame.height - scroll.contentView.bounds.maxY).rounded()
        }
        func scroll(by distance: CGFloat) async {
            guard let scroll = transcriptScrollView() else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: scroll.contentView.bounds.minY - distance))
            scroll.reflectScrolledClipView(scroll.contentView)
            await settle(seconds: 0.4)
        }
        // Straight to the view AppKit would give the event to.
        func wheel(_ delta: Int32, at point: NSPoint) async {
            guard let content = window.contentView, let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point) else { return }
            for (phase, delta) in [(Int64(1), Int32(0))] + Array(repeating: (Int64(2), delta), count: 8) + [(Int64(4), Int32(0))] {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
                cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
                cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta))
                guard let event = NSEvent(cgEvent: cg) else { return }
                hit.scrollWheel(with: event)
                try? await Task.sleep(for: .milliseconds(16))
            }
            await settle(seconds: 0.4)
        }
        var notes: [String] = []
        for (look, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
            NSApp.appearance = NSAppearance(named: look)
            chat.draft = ""
            ChatPreviewData.fill(chat, with: .formatted)
            await settle(seconds: 0.8)
            guard abs(fromEnd()) <= 1 else { return fail("opened \(fromEnd()) pt from the end") }
            guard capture("04c-end\(suffix).png") else { return false }
            let before = transcriptScrollView()?.documentView?.frame.height ?? 0
            chat.draft = (1...6).map { "Line \($0) of a longer message" }.joined(separator: "\n")
            await settle(seconds: 0.6)
            let grown = (transcriptScrollView()?.documentView?.frame.height ?? 0) - before
            guard grown > 20, abs(fromEnd()) <= 1 else { return fail("a taller draft: content grew \(grown) pt, \(fromEnd()) pt from the end") }
            guard capture("04c-tall-draft\(suffix).png") else { return false }
            chat.draft = ""
            await settle(seconds: 0.6)
            await scroll(by: 330)
            guard fromEnd() > 200 else { return fail("scrolling up was undone: \(fromEnd()) pt from the end") }
            guard capture("04c-behind\(suffix).png") else { return false }
            guard clickAccessibilityButton(labelContaining: "Jump to latest") else { return fail("no Jump to latest") }
            await settle(seconds: 0.8)
            guard abs(fromEnd()) <= 1 else { return fail("Jump to latest stopped \(fromEnd()) pt from the end") }
        }
        // A question and a queued message above the card: no text between them.
        NSApp.appearance = NSAppearance(named: .aqua)
        ChatPreviewData.fill(chat, with: .agents)
        let question = chat.pendingQuestion
        ChatPreviewData.fill(chat, with: .formatted)
        chat.pendingQuestion = question
        chat.queued = [OutgoingPrompt(text: "Then update the README")]
        await settle(seconds: 0.8)
        let stacked = fromEnd()
        if let pane = transcriptScrollView() {
            let frame = pane.convert(pane.bounds, to: nil)
            await wheel(37, at: NSPoint(x: frame.midX, y: frame.maxY - 80))
        }
        let away = fromEnd()
        let drawn = capture("04c-stacked.png")
        chat.pendingQuestion = nil
        chat.queued = []
        await settle(seconds: 0.5)
        guard drawn, abs(stacked) <= 1, away > 100 else { return fail("with a question: \(stacked) pt from the end, \(away) after scrolling up") }
        _ = clickAccessibilityButton(labelContaining: "Jump to latest")
        await settle(seconds: 0.8)
        guard let content = window.contentView, let pane = transcriptScrollView() else { return fail("no transcript") }
        let frame = pane.convert(pane.bounds, to: nil)
        // Over the text: up leaves the end and stays there.
        await wheel(20, at: NSPoint(x: frame.midX, y: frame.midY))
        let left = fromEnd()
        notes.append("wheel over the text \(Int(left)) pt")
        guard left > 20 else { return fail("the wheel over the text moved it \(left) pt") }
        _ = clickAccessibilityButton(labelContaining: "Jump to latest")
        await settle(seconds: 0.8)
        // Over the draft, the card's empty row and the strip.
        for (name, y) in [("draft", CGFloat(125)), ("controls", 72), ("strip", 32)] {
            let point = NSPoint(x: frame.midX, y: frame.minY + y)
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            await wheel(20, at: point)
            notes.append("\(name) (\(hit.map { String(describing: type(of: $0)).prefix(24) } ?? "nothing")) \(Int(fromEnd())) pt")
            _ = clickAccessibilityButton(labelContaining: "Jump to latest")
            await settle(seconds: 0.6)
            guard abs(fromEnd()) <= 1 else { return fail("after the wheel over the \(name): \(fromEnd()) pt from the end") }
        }
        return note(notes.joined(separator: "; "))
    }

    /// The steps of a run, one by one: a live line that turns into its
    /// finished form keeps its place, so the content never gets shorter.
    private func liveHeights(_ chat: ChatState) async -> [String] {
        chat.transcript.removeAll()
        chat.live = nil
        chat.liveTools = nil
        chat.liveAgents = nil
        // Taller than the window, whose height the content is at least.
        chat.transcript.append(.notice(NoticeItem(lines: (1...60).map { "Line \($0)" })))
        let id = "live-heights"
        let reading = JSONValue.object(["path": .string("README.md")])
        let usage = TokenUsage(promptTokens: 1, completionTokens: 1, cachedPromptTokens: nil, reasoningTokens: nil, source: .reported)
        let outcome = TaskOutcome(taskId: id, status: .completed, summary: "Done.", modifiedFiles: [], validation: [], unresolved: [], steps: 2, modelCalls: 2, toolCalls: 2, usage: usage, costUsd: nil, durationMs: 1000)
        let events: [(String, AgentEvent)] = [
            ("start", .taskStarted(taskId: id, objective: "Look around", continued: false)),
            ("checkpoint", .checkpoint(taskId: id, checkpointId: "c1", reason: "before the run")),
            ("request", .modelRequestStarted(taskId: id, step: 1, estimatedPromptTokens: 1)),
            ("reasoning", .modelReasoningDelta(taskId: id, text: "Looking.")),
            ("text", .modelTextDelta(taskId: id, text: "I will read the project.")),
            ("response", .modelResponse(taskId: id, text: "I will read the project.", toolCallCount: 1, usage: usage)),
            ("call", .toolCallStarted(taskId: id, callId: "h1", name: "read_file", arguments: reading)),
            ("call done", .toolCallFinished(taskId: id, callId: "h1", name: "read_file", success: true, summary: "read", durationMs: 1)),
            ("request 2", .modelRequestStarted(taskId: id, step: 2, estimatedPromptTokens: 1)),
            ("reasoning 2", .modelReasoningDelta(taskId: id, text: "One more.")),
            ("call 2", .toolCallStarted(taskId: id, callId: "h2", name: "read_file", arguments: reading)),
            ("call 2 done", .toolCallFinished(taskId: id, callId: "h2", name: "read_file", success: true, summary: "read", durationMs: 1)),
            ("request 3", .modelRequestStarted(taskId: id, step: 3, estimatedPromptTokens: 1)),
            ("text 3", .modelTextDelta(taskId: id, text: "Done.")),
            ("response 3", .modelResponse(taskId: id, text: "Done.", toolCallCount: 0, usage: usage)),
            ("completed", .taskCompleted(taskId: id, outcome: outcome)),
        ]
        var last: CGFloat = 0
        var jumps: [String] = []
        var heights: [String] = []
        for (name, event) in events {
            chat.apply(event)
            await settle(seconds: 0.15)
            let height = transcriptScrollView()?.documentView?.frame.height ?? 0
            if height < last - 1 { jumps.append("\(name) \(Int(last)) → \(Int(height))") }
            heights.append("\(name) \(Int(height))")
            last = height
        }
        log("live heights: \(heights.joined(separator: ", "))")
        return jumps
    }

    /// The largest vertical scroll view of the chat page.
    private func transcriptScrollView() -> NSScrollView? {
        func all(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return mainWindow()?.contentView.map(all)?.max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// `ChatView` in a window of its own: as narrow as the editor's right
    /// pane, or as wide as its column, and tall enough to show a long chat.
    private func captureChat(_ chat: ChatState, _ name: String, look: NSAppearance.Name, height: CGFloat, narrow: Bool = true) async -> Bool {
        let host = NSHostingView(rootView: ChatView(chat: chat).environment(\.isCompactChat, narrow).environment(appState))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: narrow ? 368 : 840, height: height), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: look)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        await settle(seconds: 0.7)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return fail("could not draw \(name)") }
        host.cacheDisplay(in: host.bounds, to: rep)
        window.contentView = nil
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name))
            return true
        } catch {
            return fail("could not write \(name): \(error.localizedDescription)")
        }
    }

    /// The Changes page end to end: tick, leave out, discard, commit, amend,
    /// push, a rejected push, pull. It rewrites the repository, so it only
    /// runs with CTX_AUTOTEST_GIT=1 on a throwaway `--project` made like
    /// this: `origin` one commit ahead of nothing, README.md ticked,
    /// services/api/app.py ticked and edited again, web/index.mjs edited,
    /// web/old-name.mjs renamed to web/new-name.mjs, logo.png untracked.
    private func changesGit() async -> Bool {
        guard ProcessInfo.processInfo.environment["CTX_AUTOTEST_GIT"] == "1" else { return note("skipped: needs CTX_AUTOTEST_GIT=1 and a throwaway repository") }
        guard let project = appState.selectedProject else { return fail("no project") }
        appState.sidebarItem = .changes
        func idle() async {
            await settle(seconds: 0.1)
            await project.includeQueue?.value
            while project.gitBusy != nil { await settle(seconds: 0.05) }
            await settle(seconds: 0.5)
        }
        /// Git behind the app's back.
        func colleague(_ arguments: [String], _ directory: URL) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", directory.path] + arguments
            try? process.run()
            process.waitUntilExit()
        }
        func file(_ path: String) -> GitFileStatus? { project.gitStatus?.files.first { $0.path == path } }
        for _ in 0..<40 where project.changeCards == nil { await settle(seconds: 0.1) }
        await settle(seconds: 0.6)
        guard capture("06c-1-page.png") else { return false }

        NSApp.appearance = NSAppearance(named: .darkAqua)
        await settle(seconds: 0.6)
        guard capture("06c-1b-dark.png") else { return false }
        appState.preferences.applyAppearance()
        if let window = mainWindow() {
            let frame = window.frame
            let inspector = appState.inspectorVisible
            appState.inspectorVisible = true
            window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 1080, height: 700), display: true)
            await settle(seconds: 1)
            guard capture("06c-1c-narrow.png") else { return false }
            // The Inspector's Commit… leads here, into the message.
            appState.sidebarItem = .project
            await settle(seconds: 0.5)
            guard clickAccessibilityButton(labelContaining: "Commit…", exact: true) else { return fail("no Commit… button in the Inspector") }
            await settle(seconds: 0.6)
            guard appState.sidebarItem == .changes, !project.wantsCommitFocus else { return fail("Commit… did not open the Changes tab") }
            appState.inspectorVisible = inspector
            window.setFrame(frame, display: true)
            await settle(seconds: 0.6)
        }
        if let app = file("services/api/app.py") {
            guard captureSheet(CommitFileSheet(project: project, file: app), "06c-1d-commit-file.png"),
                  captureSheet(NewBranchSheet(project: project), "06c-1e-new-branch.png") else { return false }
        }

        for path in ["web/index.mjs", "web/new-name.mjs", "logo.png"] {
            appState.selectChange(path: path, in: project)
            await settle(seconds: 0.5)
        }
        guard capture("06c-2-scrolled.png") else { return false }

        // Leaving a rename out brings back both of its halves.
        guard let renamed = file("web/new-name.mjs") else { return fail("no renamed file") }
        appState.setIncluded(false, files: [renamed], in: project)
        await idle()
        guard file("web/new-name.mjs")?.status == "?", file("web/old-name.mjs")?.status == "D" else { return fail("rename not left out whole: \(project.gitStatus?.files.map { $0.status + " " + $0.path } ?? [])") }
        // Two quick ticks both count.
        guard let new = file("web/new-name.mjs"), let old = file("web/old-name.mjs") else { return false }
        appState.setIncluded(true, files: [new], in: project)
        appState.setIncluded(true, files: [old], in: project)
        await idle()
        guard file("web/new-name.mjs")?.status == "R" else { return fail("rename not ticked again") }
        // Discarding a ticked rename restores the old name.
        guard let again = file("web/new-name.mjs") else { return false }
        await appState.discard([again], staged: true, in: project)
        await idle()
        let root = URL(fileURLWithPath: project.root)
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        guard file("web/new-name.mjs") == nil, file("web/old-name.mjs") == nil, exists("web/old-name.mjs"), !exists("web/new-name.mjs") else { return fail("rename not discarded") }
        // The edit made after ticking goes, the ticked part stays.
        guard let app = file("services/api/app.py"), app.status == "MM" else { return fail("app.py is not half ticked") }
        await appState.discard([app], staged: false, in: project)
        await idle()
        guard file("services/api/app.py")?.status == "M", file("services/api/app.py")?.staged == true else { return fail("discard touched the ticked part of app.py") }

        project.commitMessage = "Add rate limiting to the API"
        await settle(seconds: 0.3)
        guard capture("06c-3-ready.png") else { return false }
        guard clickAccessibilityButton(labelContaining: "Commit 2 files to main") else { return fail("no “Commit 2 files to main” button") }
        await idle()
        guard project.gitStatus?.headSubject == "Add rate limiting to the API", project.gitStatus?.ahead == 1, project.commitMessage.isEmpty else { return fail("commit did not happen") }
        // Amending keeps the message.
        if let index = file("web/index.mjs") { appState.setIncluded(true, files: [index], in: project) }
        await idle()
        await appState.commitFromBox(in: project, amend: true)
        await idle()
        guard project.gitStatus?.headSubject == "Add rate limiting to the API", project.gitStatus?.ahead == 1, file("web/index.mjs") == nil else { return fail("amend failed") }
        // The rest away: the page is clean and offers to push.
        await appState.discard(project.gitStatus?.unstagedFiles ?? [], staged: false, in: project)
        await idle()
        guard project.gitStatus?.files.isEmpty == true, !exists("logo.png"), exists("docs/remove-me.md") else { return fail("discard all left files") }
        guard capture("06c-4-clean.png") else { return false }

        // A colleague pushes first (prepared in ../colleague): rejected, pull, push.
        guard clickAccessibilityButton(labelContaining: "Push 1 commit") else { return fail("no “Push 1 commit” button") }
        await settle(seconds: 0.8)
        guard capture("06c-5-push.png") else { return false }
        guard clickAccessibilityButton(labelContaining: "Options") else { return fail("no Options button") }
        await settle(seconds: 0.4)
        guard capture("06c-6-push-options.png") else { return false }
        colleague(["push", "-q"], root.deletingLastPathComponent().appendingPathComponent("colleague"))
        guard clickAccessibilityButton(labelContaining: "Push", exact: true) else { return fail("no Push button in the window") }
        await idle()
        guard capture("06c-7-rejected.png") else { return false }
        guard clickAccessibilityButton(labelContaining: "Pull", exact: true) else { return fail("no Pull button in the window") }
        await idle()
        guard project.gitStatus?.behind == 0, (project.gitStatus?.ahead ?? 0) == 2 else { return fail("pull failed: ahead \(project.gitStatus?.ahead ?? -1), behind \(project.gitStatus?.behind ?? -1)") }
        guard capture("06c-8-pulled.png") else { return false }
        guard clickAccessibilityButton(labelContaining: "Push", exact: true) else { return fail("no Push button after the pull") }
        await idle()
        guard project.gitStatus?.ahead == 0 else { return fail("push failed") }
        await appState.checkout("fix-price-format", create: false, in: project)
        await idle()
        guard capture("06c-9-pushed.png"), captureSheet(PushSheet(project: project), "06c-10-publish.png") else { return false }
        colleague(["remote", "remove", "origin"], root)
        await appState.refreshGit(project: project)
        return captureSheet(PushSheet(project: project), "06c-11-no-remote.png")
    }

    /// The Changes page as the window server shows it (`06d-*.png`): real
    /// window corners, menus and confirmations, which `capture` cannot see.
    /// Needs the same throwaway repository as `changesGit`; changes nothing.
    private func changesLook() async -> Bool {
        guard ProcessInfo.processInfo.environment["CTX_AUTOTEST_GIT"] == "1" else { return note("skipped: needs CTX_AUTOTEST_GIT=1 and a throwaway repository") }
        guard let project = appState.selectedProject else { return fail("no project") }
        appState.sidebarItem = .changes
        for _ in 0..<40 where project.changeCards == nil { await settle(seconds: 0.1) }
        await settle(seconds: 0.8)
        func look(_ tag: String) async {
            await shoot("06d-\(tag)-1-page")
            for (path, name) in [("docs/remove-me.md", "2-deleted"), ("web/index.mjs", "3-end")] {
                appState.selectChange(path: path, in: project)
                await settle(seconds: 0.6)
                await shoot("06d-\(tag)-\(name)")
            }
            await openMenu("Switch branches", "06d-\(tag)-4-branch")
            await openMenu("More ways to commit", "06d-\(tag)-5-commit")
            await openMenu("More for files", "06d-\(tag)-6-not-included")
            await openMenu("Pull", "06d-\(tag)-7-pull", right: true, exact: true)
            await openMenu("README.md, Edited", "06d-\(tag)-8-file", right: true, choose: "Discard changes…")
            await settle(seconds: 0.8)
            await shoot("06d-\(tag)-9-discard")
            await cancel()
            await openMenu("README.md, Edited", nil, right: true, choose: "Commit only this file…")
            await settle(seconds: 0.8)
            await shoot("06d-\(tag)-a-commit-file")
            await cancel()
            _ = clickAccessibilityButton(labelContaining: "Push", exact: true)
            await settle(seconds: 0.8)
            await shoot("06d-\(tag)-b-push")
            await cancel()
            appState.selectChange(path: "logo.png", in: project)
            await settle(seconds: 0.6)
            func texts(_ view: NSView) -> [NSTextView] { ((view as? NSTextView).map { [$0] } ?? []) + view.subviews.flatMap(texts) }
            let page = mainWindow()?.contentView.map(texts)?.first { $0.identifier == TextFind.identifier }
            page?.selectAll(nil)
            await settle(seconds: 0.4)
            await shoot("06d-\(tag)-c-selected")
            page?.setSelectedRange(NSRange(location: 0, length: 0))
            await openMenu("Switch branches", nil, choose: "New branch…")
            await settle(seconds: 0.7)
            await shoot("06d-\(tag)-d-new-branch")
            await cancel()
            await openMenu("More ways to commit", nil, choose: "Undo last commit…")
            await settle(seconds: 0.7)
            await shoot("06d-\(tag)-e-undo")
            await cancel()
        }
        /// The sheet is not in the accessibility tree until it has landed.
        func cancel() async {
            for _ in 0..<10 where mainWindow()?.attachedSheet != nil {
                _ = clickAccessibilityButton(labelContaining: "Cancel", exact: true)
                await settle(seconds: 0.6)
            }
        }
        // Menus from a right-click only open in the active app.
        NSApp.activate(ignoringOtherApps: true)
        mainWindow()?.makeKeyAndOrderFront(nil)
        await settle(seconds: 0.4)
        missingEntries = []
        await look("light")
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await settle(seconds: 0.6)
        await look("dark")
        appState.preferences.applyAppearance()
        return missingEntries.isEmpty ? true : fail(missingEntries.joined(separator: "; "))
    }

    /// What `openMenu` was to choose and did not find.
    private var missingEntries: [String] = []

    /// Clicks a menu open, photographs it, and picks an item or closes it.
    private func openMenu(_ label: String, _ name: String?, right: Bool = false, exact: Bool = false, choose: String? = nil) async {
        if !clickAccessibilityButton(labelContaining: label, exact: exact, right: right) { log("look: no menu “\(label)”") }
        await settle(seconds: 0.4)
        guard MenuPresenter.shared.isOpen else { return log("look: “\(label)” opened no menu") }
        if let name { await shoot(name) }
        if let choose, !MenuPresenter.shared.choose(titled: choose) {
            log("look: “\(label)” has no “\(choose)”")
            missingEntries.append("“\(label)” has no “\(choose)”")
        }
        MenuPresenter.shared.close()
        await settle(seconds: 0.2)
    }

    private func shoot(_ name: String) async {
        Self.shootWindows(name, into: directory)
        await settle(seconds: 0.05)
    }

    /// This process's windows only, one file each: `name.png`, `name~1.png`…
    private static func shootWindows(_ name: String, into directory: URL) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowOwnerPID as String] as? Int32 == pid }
        for (index, window) in windows.reversed().enumerated() {
            guard let number = window[kCGWindowNumber as String] as? Int else { continue }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-x", "-o", "-l\(number)", directory.appendingPathComponent(index == 0 ? "\(name).png" : "\(name)~\(index).png").path]
            try? process.run()
            process.waitUntilExit()
        }
    }

    /// A window's content alone, drawn off screen.
    private func captureSheet<V: View>(_ view: V, _ name: String) -> Bool {
        let host = NSHostingView(rootView: view.environment(appState))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return fail("could not draw \(name)") }
        host.cacheDisplay(in: host.bounds, to: rep)
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent(name))
            return true
        } catch {
            return fail("could not write \(name): \(error.localizedDescription)")
        }
    }

    /// Clicks the first accessibility button whose description or title
    /// contains `fragment`. The element is located through the process's own
    /// `AXUIElement` tree (inspecting one's own process needs no
    /// assistive-access permission; SwiftUI's in-process `accessibilityChildren`
    /// stays empty until an AX client asks), then a mouse down/up pair is sent
    /// to the window at the element's centre, which triggers the SwiftUI
    /// `Button` exactly like a click (`accessibilityPerformPress` does not).
    /// `point` picks another spot from the element's frame (top-left origin).
    /// When nothing matches, the tree is dumped to `ax-dump.txt` for diagnosis.
    /// With a sheet open, only the sheet's buttons count.
    private func clickAccessibilityButton(labelContaining fragment: String, exact: Bool = false, menu: Bool = false, right: Bool = false, at point: ((CGRect) -> CGPoint)? = nil) -> Bool {
        guard let main = mainWindow() else { return false }
        let window = main.attachedSheet ?? main
        let needsSheet = main.attachedSheet != nil
        let application = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            log("accessibility: could not list the application's windows")
            return false
        }
        func attribute(_ element: AXUIElement, _ name: String) -> String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return "" }
            return value as? String ?? ""
        }
        var visited = 0
        var dump: [String] = []
        var found: AXUIElement?
        func walk(_ element: AXUIElement, depth: Int, inSheet: Bool) {
            guard found == nil, depth < 40, visited < 20_000 else { return }
            visited += 1
            let role = attribute(element, kAXRoleAttribute as String)
            let inSheet = inSheet || role == kAXSheetRole as String
            let labels = [attribute(element, kAXDescriptionAttribute as String), attribute(element, kAXTitleAttribute as String)].filter { !$0.isEmpty }
            let text = labels.joined(separator: " | ")
            if dump.count < 800 {
                dump.append(String(repeating: "  ", count: depth) + "\(role) \(Self.clip(text, 100))")
            }
            let roles = menu ? [kAXMenuButtonRole as String, kAXPopUpButtonRole as String] : [kAXButtonRole as String]
            if roles.contains(role), inSheet || !needsSheet, exact ? labels.contains(fragment) : text.localizedCaseInsensitiveContains(fragment) {
                found = element
                return
            }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success else { return }
            for child in (childrenRef as? [AXUIElement]) ?? [] {
                walk(child, depth: depth + 1, inSheet: inSheet)
            }
        }
        for axWindow in axWindows {
            walk(axWindow, depth: 0, inSheet: false)
        }
        guard let found, let frame = Self.axFrame(found) else {
            let url = directory.appendingPathComponent("ax-dump.txt")
            try? dump.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
            log("accessibility: no button containing “\(fragment)” among \(visited) elements; tree in \(url.path)")
            return false
        }
        // AX frames have a top-left origin on the primary screen; AppKit's screen space a bottom-left one.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let target = point?(frame) ?? CGPoint(x: frame.midX, y: frame.midY)
        let centre = window.convertPoint(fromScreen: NSPoint(x: target.x, y: primaryHeight - target.y))
        let time = ProcessInfo.processInfo.systemUptime
        guard let down = NSEvent.mouseEvent(with: right ? .rightMouseDown : .leftMouseDown, location: centre, modifierFlags: [], timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
              let up = NSEvent.mouseEvent(with: right ? .rightMouseUp : .leftMouseUp, location: centre, modifierFlags: [], timestamp: time + 0.05, windowNumber: window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) else {
            log("accessibility: could not synthesize the click events")
            return false
        }
        if right {
            // Through the queue, as from the mouse: a menu runs its own event loop.
            // `mouseEvent(with:…)` leaves the button number at 0, which SwiftUI takes for a left click.
            for event in [down, up] {
                guard let copy = event.cgEvent?.copy() else { continue }
                copy.setIntegerValueField(.mouseEventButtonNumber, value: 1)
                if let click = NSEvent(cgEvent: copy) { NSApp.postEvent(click, atStart: false) }
            }
        } else {
            window.sendEvent(down)
            window.sendEvent(up)
        }
        log("accessibility: clicked “\(Self.clip(attribute(found, kAXDescriptionAttribute as String), 80))” at (\(Int(centre.x)), \(Int(centre.y))) in window coordinates\(window.isKeyWindow ? "" : ", window not key")\(NSApp.isActive ? "" : ", app not active")")
        return true
    }

    /// Screen frame (top-left origin) of an accessibility element.
    private static func axFrame(_ element: AXUIElement) -> CGRect? {
        var positionRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let positionValue = positionRef, CFGetTypeID(positionValue) == AXValueGetTypeID(),
              let sizeValue = sizeRef, CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(positionValue, to: AXValue.self), .cgPoint, &position),
              AXValueGetValue(unsafeDowncast(sizeValue, to: AXValue.self), .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func waitForFinish() async -> Bool {
        guard let chat else { return fail("no chat to wait for") }
        let deadline = Date().addingTimeInterval(UITestDriver.taskTimeout)
        while Date() < deadline {
            if case .failed(let failure) = appState.connection {
                return fail("backend failed while the task ran — \(failure.title): \(Self.clip(failure.detail, 400))")
            }
            switch chat.status {
            case .finished(let status):
                let detail = "status \(status.rawValue) · \(chat.transcript.count) transcript items · \(chat.transcript.allToolCalls.count) tool calls"
                    + (chat.lastError.map { " · error: \(Self.clip($0, 300))" } ?? "")
                if status == .failed, let lastError = chat.lastError {
                    return fail("task failed: \(Self.clip(lastError, 400))")
                }
                return note(detail)
            case .idle:
                if let lastError = chat.lastError {
                    return fail("task/run failed: \(Self.clip(lastError, 400))")
                }
            case .running, .loadingHistory:
                break
            }
            await sleep(nanoseconds: UITestDriver.pollInterval)
        }
        return fail("task did not finish within \(Int(UITestDriver.taskTimeout)) s (status \(Self.describe(chat.status)))")
    }

    /// The picker in a chat: it opens above the composer, its search field has
    /// the keyboard, and typing filters the list.
    private func modelPicker(screenshot: String) async -> Bool {
        guard let panel = await openPicker() else { return fail("the model picker did not open") }
        defer { appState.modelPickerVisible = false }
        guard capture(screenshot) else { return false }
        guard let field = panel.firstResponder as? NSTextView, field.isFieldEditor else { return fail("the search field does not have the focus (\(String(describing: panel.firstResponder)))") }
        press("mock", into: panel)
        await settle()
        guard field.string == "mock" else { return fail("typing did not reach the search field: “\(field.string)”") }
        guard capture("05-model-picker-search.png") else { return false }
        appState.modelPickerVisible = false
        await settle(seconds: 0.3)
        return Self.pickerPanel() == nil ? note("search takes typing") : fail("the picker stayed open")
    }

    /// Clicks the top bar's search field (centred in the window, 26 pt from
    /// the top) through `NSWindow.sendEvent`, so AppKit's title-strip routing
    /// applies, and expects the command palette to open.
    private func clickSearchField() async -> Bool {
        guard let window = mainWindow(), let content = window.contentView else { return fail("no window") }
        appState.paletteVisible = false
        let point = NSPoint(x: content.bounds.midX, y: content.bounds.height - 26)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else {
                return fail("could not create the click")
            }
            window.sendEvent(event)
            await settle(seconds: 0.05)
        }
        await settle(seconds: 0.4)
        let opened = appState.paletteVisible
        appState.paletteVisible = false
        return opened ? note("palette opened") : fail("clicking the search field did not open the palette")
    }

    /// Double-clicks empty top-bar space (between the search field and the
    /// right-hand controls) and expects the window to zoom, then zooms it
    /// back.
    private func doubleClickTopBar() async -> Bool {
        guard let window = mainWindow(), let content = window.contentView else { return fail("no window") }
        let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
        guard action != "Minimize", action != "None", action != "Do Nothing" else {
            return note("title-bar double-click is set to “\(action)” in System Settings; skipped")
        }
        // An inactive window swallows the first click on anything but a control.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        await settle(seconds: 0.3)
        let wasZoomed = window.isZoomed
        let point = NSPoint(x: content.bounds.midX + 195, y: content.bounds.height - 26)
        for clicks in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0) else {
                    return fail("could not create the click")
                }
                window.sendEvent(event)
                await settle(seconds: 0.03)
            }
        }
        await settle(seconds: 1.0)
        let zoomed = window.isZoomed != wasZoomed
        if zoomed {
            window.zoom(nil)
            await settle(seconds: 0.8)
        }
        return zoomed ? note("window zoomed and restored") : fail("double-clicking empty top-bar space did not zoom the window")
    }

    /// A parallel session: creates a worktree of the project (nested under
    /// it in the sidebar, selected, empty chat), captures the window, then
    /// removes it together with its branch and expects the parent back.
    private func worktree(screenshot: String) async -> Bool {
        guard let parent = appState.selectedProject else { return fail("no selected project") }
        guard parent.isGitRepository else { return note("skipped: the project is not a git repository") }
        let before = appState.projects.count
        guard let worktree = await appState.newWorktree(in: parent, name: "Self test") else { return fail("worktree/create failed (see the toasts)") }
        await settle(seconds: 0.8)
        guard worktree.isWorktree, worktree.parentRoot == parent.root else { return fail("the new project is not a worktree of \(parent.name): \(worktree.info.git.map { "\($0)" } ?? "no git")") }
        guard appState.selectedProjectId == worktree.id, appState.selectedSessionId == nil else { return fail("the worktree's empty chat is not selected") }
        guard appState.topLevelProjects.contains(where: { $0.id == parent.id }), !appState.topLevelProjects.contains(where: { $0.id == worktree.id }) else { return fail("the worktree is not nested under its parent") }
        let branch = worktree.branch ?? "?"
        let captured = capture(screenshot)
        await appState.removeWorktree(worktree, deleteBranch: true)
        await settle(seconds: 0.4)
        guard appState.projects.count == before, appState.project(for: worktree.id) == nil else { return fail("the worktree project is still open after worktree/remove") }
        guard !FileManager.default.fileExists(atPath: worktree.root) else { return fail("the worktree folder still exists: \(worktree.root)") }
        guard appState.selectedProjectId == parent.id else { return fail("the parent was not reselected after the removal") }
        _ = note("created \(branch) at \(worktree.root), nested under \(parent.name), removed with its branch")
        return captured
    }

    // MARK: Editor mode

    /// Files opened without a line (a click in the tree) start at the first
    /// column, whatever the window and the panes do around them: new, back
    /// from another tab, back from Agent mode and closed and opened again.
    private func editorLeftEdge() async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        let previous = appState.sidebarItem
        defer { appState.sidebarItem = previous }
        let workspace = appState.editor(for: project)
        let root = URL(fileURLWithPath: project.root)
        let listed = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.compactMap { $0 as? URL } ?? []
        let paths = listed.filter { ["md", "py", "rs", "swift", "txt", "mjs"].contains($0.pathExtension) }.map { AppState.relativePath($0.path, root: project.root) }.sorted().prefix(6)
        guard paths.count > 1 else { return fail("needs two text files") }
        var (looks, wrong) = (0, [String]())
        func look(_ when: String) async {
            // The one before stays on screen until the file is read.
            func isShown() -> Bool {
                guard let document = workspace.documents.first(where: { $0.path == workspace.selectedPath }), !document.loading else { return false }
                return (findableTextView() as? CodeTextView)?.string == document.text
            }
            for _ in 0..<60 where !isShown() { await settle(seconds: 0.05) }
            for wait in [0.0, 0.25, 0.6] {
                if wait > 0 { await settle(seconds: wait) }
                guard let clip = findableTextView()?.enclosingScrollView?.contentView else { wrong.append("\(when): no editor"); return }
                looks += 1
                let (x, left) = (clip.bounds.origin.x, -clip.contentInsets.left)
                if abs(x - left) > 0.5 { wrong.append("\(when) after \(wait) s: x \(x), not \(left), \(clip.bounds.width) wide") }
            }
        }
        for round in 1...2 {
            for path in paths {
                appState.openInEditor(path: path, in: project)
                await look("\(path), opened (\(round))")
            }
            for path in paths.prefix(3) {
                appState.openInEditor(path: path, in: project)
                await look("\(path), back to its tab (\(round))")
            }
            appState.sidebarItem = .chat
            await settle(seconds: 0.4)
            appState.sidebarItem = .editor
            await look("back from Agent mode (\(round))")
            for document in workspace.documents { workspace.close(document) }
            await settle(seconds: 0.3)
        }
        wrong.forEach { log("left edge: \($0)") }
        return wrong.isEmpty ? note("\(looks) looks") : fail("\(wrong.count) of \(looks) looks were scrolled sideways")
    }

    /// The whole editor mode with README.md and `path` open, the cursor on the
    /// definition at `name` and the terminal running, then each left pane,
    /// without the chat, in the dark and at the smallest width.
    private func editorMode(_ path: String, name: (line: Int, column: Int, length: Int), query: String, prefix: String) async -> Bool {
        guard let project = appState.selectedProject, let window = mainWindow() else { return fail("no selected project or window") }
        let previous = (item: appState.sidebarItem, frame: window.frame, appearance: NSApp.appearance)
        defer {
            NSApp.appearance = previous.appearance
            appState.preferences.applyAppearance()
            window.setFrame(previous.frame, display: true)
            (appState.editorPanel, appState.editorChatVisible, appState.editorTerminalVisible) = (.files, true, false)
            appState.sidebarItem = previous.item
        }
        window.setContentSize(NSSize(width: 1440, height: 900))
        appState.openInEditor(path: "README.md", line: 1, in: project)
        await settle(seconds: 0.5)
        appState.openInEditor(path: path, line: name.line, selecting: (name.column, name.length), in: project)
        guard appState.isEditorMode else { return fail("opening a file did not enter the editor mode") }
        await settle(seconds: 1.2)
        appState.toggleEditorTerminal()
        appState.runInTerminal("ls")
        await settle(seconds: 1.8)
        guard appState.isEditorMode, appState.editorTerminalVisible else { return fail("running a command did not show the terminal under the editor") }
        guard let shell = appState.terminals(for: project).selected?.view, shell.window != nil else { return fail("the terminal pane shows no shell") }
        let output = String(decoding: shell.getTerminal().getBufferAsData(), as: UTF8.self)
        guard output.contains("README.md") else { return fail("the command printed nothing in the terminal") }
        guard project.fileTree.selectedPath == path else { return fail("the tree selects \(project.fileTree.selectedPath ?? "nothing"), not the open file") }
        guard capture("\(prefix)-1.png") else { return false }

        guard let first = appState.editor(for: project).documents.first else { return fail("no open file") }
        first.edited(first.text + "\n")
        AppCommands.findInFiles(appState: appState)
        let search = appState.editor(for: project).search
        search.query = query
        await settle(seconds: 1.5)
        guard appState.isEditorMode, !appState.paletteVisible, appState.editorPanel == .search else { return fail("⌘⇧F did not open the Search pane") }
        guard search.matchCount > 0 else { return fail("no line contains \(query)") }
        guard capture("\(prefix)-2-search.png") else { return false }

        appState.editorPanel = .changes
        appState.editorTerminalVisible = false
        await settle(seconds: 1.2)
        guard capture("\(prefix)-3-changes.png") else { return false }
        if let other = project.gitStatus?.files.first(where: { $0.path.hasSuffix("test_app.py") }) {
            guard clickAccessibilityButton(labelContaining: (other.path as NSString).lastPathComponent) else { return fail("no row for \(other.path)") }
            await settle(seconds: 0.8)
            guard appState.isEditorMode, appState.editor(for: project).selectedPath == other.path else { return fail("clicking a change did not open it in the editor") }
            appState.openInEditor(path: path, in: project)
            await settle(seconds: 0.4)
        }
        // Another file and back, and Agent and back: the file is where it was left.
        guard let document = appState.editor(for: project).selected, document.path == path else { return fail("\(path) is not the open file") }
        func position() -> (line: Int, y: CGFloat) { (document.cursorLine, findableTextView()?.enclosingScrollView?.contentView.bounds.origin.y ?? -1) }
        appState.openInEditor(path: path, line: name.line, in: project)
        await settle(seconds: 0.4)
        let left = position()
        for leave in [{ self.appState.openInEditor(path: "README.md", in: project) }, { self.appState.setEditorMode(false) }] {
            leave()
            await settle(seconds: 0.4)
            appState.openInEditor(path: path, in: project)
            await settle(seconds: 0.6)
            let back = position()
            guard left.line == name.line, back.line == left.line, abs(back.y - left.y) < 1 else { return fail("\(path) was left at line \(left.line), \(left.y) pt and came back at \(back.line), \(back.y) pt") }
        }

        // The panes' edges follow the mouse.
        let preferences = appState.preferences
        let sizes = (panel: preferences.editorPanelWidth, chat: preferences.editorChatWidth, terminal: preferences.editorTerminalHeight)
        defer { (preferences.editorPanelWidth, preferences.editorChatWidth, preferences.editorTerminalHeight) = sizes }
        (preferences.editorPanelWidth, preferences.editorChatWidth, preferences.editorTerminalHeight) = (228, 368, 176)
        appState.editorTerminalVisible = true
        await settle(seconds: 0.6)
        if NSApp.isActive {
            let width = window.contentLayoutRect.width
            await drag(from: NSPoint(x: 44 + 228, y: 500), to: NSPoint(x: 44 + 288, y: 500), in: window)
            await drag(from: NSPoint(x: width - 368, y: 500), to: NSPoint(x: width - 408, y: 500), in: window)
            await drag(from: NSPoint(x: 600, y: 26 + 176), to: NSPoint(x: 600, y: 26 + 226), in: window)
            await settle(seconds: 0.3)
            let dragged = (preferences.editorPanelWidth, preferences.editorChatWidth, preferences.editorTerminalHeight)
            guard abs(dragged.0 - 288) < 2, abs(dragged.1 - 408) < 2, abs(dragged.2 - 226) < 2 else { return fail("dragged the panes to \(dragged), not 288, 408 and 226") }
        } else { log("pane drags skipped: the app is in the background") }
        appState.editorTerminalVisible = false

        appState.editorPanel = nil
        appState.editorChatVisible = false
        await settle(seconds: 0.8)
        guard capture("\(prefix)-4-no-panes.png") else { return false }

        (appState.editorPanel, appState.editorChatVisible, appState.editorTerminalVisible) = (.files, true, true)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await settle(seconds: 1.0)
        guard capture("\(prefix)-5-dark.png") else { return false }
        NSApp.appearance = previous.appearance
        appState.preferences.applyAppearance()

        window.setContentSize(NSSize(width: 960, height: 700))
        await settle(seconds: 1.0)
        guard capture("\(prefix)-6-narrow.png") else { return false }

        first.edited(first.savedText)
        for document in appState.editor(for: project).documents { appState.closeDocument(document, in: project) }
        appState.editorTerminalVisible = false
        window.setContentSize(NSSize(width: 1440, height: 900))
        await settle(seconds: 0.8)
        return capture("\(prefix)-7-empty.png")
    }

    /// A new chat, its first message and picking another chat, all from the
    /// pane beside the code: the window stays in the editor.
    private func editorChat() async -> Bool {
        guard appState.selectedProject != nil else { return fail("no selected project") }
        let previous = (item: appState.sidebarItem, session: appState.selectedSessionId)
        appState.setEditorMode(true)
        appState.editorChatVisible = false
        appState.newChat()
        await settle(seconds: 0.8)
        guard appState.isEditorMode, appState.editorChatVisible else { return fail("New chat left the editor or kept its chat hidden") }
        guard capture("08c-editor-new-chat.png") else { return false }
        await appState.send(UITestDriver.prompt)
        guard appState.isEditorMode, let session = appState.selectedSessionId else { return fail("the first message left the editor") }
        for _ in 0..<80 where appState.selectedChat?.isRunning == true { await settle(seconds: 0.25) }
        await settle(seconds: 0.6)
        guard capture("08c-editor-sent.png") else { return false }
        await appState.select(session: previous.session ?? session)
        guard appState.isEditorMode else { return fail("choosing a chat left the editor") }
        appState.setEditorMode(false)
        guard appState.sidebarItem == previous.item else { return fail("Agent returned to \(appState.sidebarItem.rawValue), not \(previous.item.rawValue)") }
        return true
    }

    /// Opens `path` in the editor and checks tree-sitter coloured it: the
    /// regex highlighter paints the text storage, tree-sitter the layout
    /// manager's temporary attributes, with types and functions as well.
    private func editorHighlighting(_ path: String, screenshot: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        let previous = appState.sidebarItem
        appState.openInEditor(path: path, line: 1, in: project)
        var colors: Set<String> = []
        for _ in 0..<40 where colors.count < 4 {
            await settle(seconds: 0.25)
            colors = editorTemporaryColors()
        }
        let captured = capture(screenshot)
        let sideways = findableTextView()?.enclosingScrollView.map { $0.contentView.bounds.origin.x + $0.contentView.contentInsets.left } ?? 0
        appState.sidebarItem = previous
        guard abs(sideways) <= 0.5 else { return fail("\(path) opened scrolled \(sideways) pt sideways, under the gutter") }
        guard colors.count >= 4 else { return fail("\(path) has \(colors.count) tree-sitter colours, expected 4 or more") }
        _ = note("\(path): \(colors.count) tree-sitter colours")
        return captured
    }

    /// The visible text view that has a find bar: the editor's or the diff's.
    private func findableTextView() -> NSTextView? {
        mainWindow()?.contentView.flatMap { TextFind.first(in: $0) }
    }

    private func findBarVisible() -> Bool {
        findableTextView()?.enclosingScrollView?.isFindBarVisible ?? false
    }

    private func hideFindBar() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.hideFindInterface.rawValue
        findableTextView()?.performTextFinderAction(item)
    }

    /// ⌘F on the Changes tab (after `changesTab` selected a file): the
    /// diff's find bar opens, with the gutter beside the text below it.
    private func changesFind(screenshot: String) async -> Bool {
        guard !(appState.selectedProject?.changeCards ?? []).isEmpty else { return note("no diff shown; nothing to find in") }
        appState.sidebarItem = .changes
        await settle(seconds: 0.4)
        AppCommands.find(appState: appState)
        await settle(seconds: 0.8)
        let visible = findBarVisible()
        let captured = capture(screenshot)
        hideFindBar()
        guard visible else { return fail("⌘F did not open the diff's find bar") }
        return captured
    }

    /// ⌘F on the Editor tab: the text view's find bar opens over the file.
    private func editorFind(_ path: String, screenshot: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        let previous = appState.sidebarItem
        appState.openInEditor(path: path, line: 1, in: project)
        // The editor of this file, settled: switching tab and document at
        // once builds the text view twice, and a find bar opened on the
        // first one goes with it.
        for _ in 0..<20 where !(findableTextView() is CodeTextView) { await settle(seconds: 0.25) }
        await settle(seconds: 0.6)
        // Line 1 was asked for: the file starts at its top, before any bar.
        let opened = findableTextView()?.enclosingScrollView.map { $0.contentView.bounds.origin.y + $0.contentView.contentInsets.top } ?? 0
        guard opened <= 0.5 else { return fail("\(path) opened scrolled \(opened) pt past its first line") }
        let sideways = findableTextView()?.enclosingScrollView.map { $0.contentView.bounds.origin.x + $0.contentView.contentInsets.left } ?? 0
        guard abs(sideways) <= 0.5 else { return fail("\(path) opened scrolled \(sideways) pt sideways, under the gutter") }
        AppCommands.find(appState: appState)
        await settle(seconds: 1.4)
        let visible = findBarVisible()
        let captured = capture(screenshot)
        // The first line stays below the bar, not under it.
        let covered = findableTextView()?.enclosingScrollView.map { $0.contentView.bounds.origin.y > -$0.contentView.contentInsets.top + 0.5 } ?? false
        let coverage = findableTextView()?.enclosingScrollView.map { "scrolled to \($0.contentView.bounds.origin.y) with \($0.contentView.contentInsets.top) pt under the bar" } ?? "no scroll view"
        hideFindBar()
        let diagnosis = "text view \(findableTextView().map { String(describing: type(of: $0)) } ?? "none") · first responder \(mainWindow()?.firstResponder.map { String(describing: type(of: $0)) } ?? "none")"
        appState.sidebarItem = previous
        guard visible else { return fail("⌘F did not open the editor's find bar (\(diagnosis))") }
        guard !covered else { return fail("the find bar covers the first line of the file (\(coverage))") }
        return captured
    }

    /// ⌘⇧F: the palette lists the lines containing `query` first; opening a
    /// match shows its file in the Editor with the match selected.
    private func findInFiles(_ query: String, screenshot: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        appState.showPalette(.files, seed: query)
        await settle(seconds: 2.0)
        let captured = capture(screenshot)
        appState.paletteVisible = false
        guard let match = (try? await project.backend.filesGrep(projectId: project.id, query: query, limit: 5, perFile: 1))?.matches.first else {
            return fail("files/grep found no line containing \(query)")
        }
        let previous = appState.sidebarItem
        appState.openInEditor(path: match.path, line: match.line, selecting: (match.column, match.length), in: project)
        var selected = ""
        for _ in 0..<24 where selected.caseInsensitiveCompare(query) != .orderedSame {
            await settle(seconds: 0.25)
            guard let textView = findableTextView(), appState.editor(for: project).selectedPath == match.path else { continue }
            let range = textView.selectedRange()
            if NSMaxRange(range) <= (textView.string as NSString).length { selected = (textView.string as NSString).substring(with: range) }
        }
        appState.sidebarItem = previous
        guard selected.caseInsensitiveCompare(query) == .orderedSame else {
            return fail("\(match.path):\(match.line) opened with “\(selected)” selected, expected “\(query)”")
        }
        _ = note("\(match.path):\(match.line) opened with the match selected")
        return captured
    }

    /// A file handed to the app (Finder's Open With) that lies in the open
    /// project shows in its Editor tab.
    private func openFileFromOutside(_ path: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        let previous = appState.sidebarItem
        let count = appState.projects.count
        await appState.openExternal(url: URL(fileURLWithPath: project.root).appendingPathComponent(path))
        await settle(seconds: 0.4)
        let selected = appState.editor(for: project).selectedPath
        let tab = appState.sidebarItem
        appState.sidebarItem = previous
        guard appState.projects.count == count else { return fail("opening \(path) opened another project") }
        guard selected == path, tab == .editor else { return fail("\(path) opened as \(selected ?? "nothing") on the \(tab.rawValue) tab") }
        return note("\(path) opened in the Editor of \(project.name)")
    }

    /// The Files tab's New Folder · New File · Rename · Duplicate in a
    /// scratch folder of the project (removed again), with the tree's name
    /// field on screen for the screenshot.
    private func fileOperations(screenshot: String) async -> Bool {
        guard let project = appState.selectedProject else { return fail("no selected project") }
        let tree = project.fileTree
        let folder = "selftest-files-\(ProcessInfo.processInfo.processIdentifier)"
        let root = URL(fileURLWithPath: project.root)
        func onDisk(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }
        func wait(for condition: () -> Bool) async -> Bool {
            for _ in 0..<20 where !condition() { await settle(seconds: 0.25) }
            return condition()
        }
        let previous = (appState.sidebarItem, appState.inspectorVisible, appState.inspectorTab)
        appState.showFilesTab()
        tree.loadRootIfNeeded()
        defer {
            (appState.sidebarItem, appState.inspectorVisible, appState.inspectorTab) = previous
            tree.editing = nil
        }

        appState.createEntry(named: folder, in: "", isDirectory: true, project: project)
        guard await wait(for: { onDisk(folder) }) else { return fail("New Folder did not create \(folder)") }
        defer {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(folder))
            tree.reload()
        }
        appState.createEntry(named: "draft.md", in: folder, isDirectory: false, project: project)
        guard await wait(for: { onDisk(folder + "/draft.md") && tree.selectedPath == folder + "/draft.md" }) else { return fail("New File did not create and select draft.md (on disk \(onDisk(folder + "/draft.md")), selected \(tree.selectedPath ?? "none"), toasts \(appState.toasts.toasts.map(\.message)))") }
        guard appState.editor(for: project).selectedPath == folder + "/draft.md" else { return fail("the new file did not open in the Editor") }

        appState.renameEntry(at: folder + "/draft.md", to: "notes.md", in: project)
        guard await wait(for: { onDisk(folder + "/notes.md") && !onDisk(folder + "/draft.md") }) else { return fail("Rename did not move draft.md to notes.md") }
        guard await wait(for: { appState.editor(for: project).selectedPath == folder + "/notes.md" && tree.selectedPath == folder + "/notes.md" }) else {
            return fail("the open document and the selection did not follow the rename (editor \(appState.editor(for: project).selectedPath ?? "none"), tree \(tree.selectedPath ?? "none"))")
        }

        guard let node = tree.node(at: folder + "/notes.md") else { return fail("the tree does not list the renamed file") }
        appState.duplicateEntry(node, in: project)
        guard await wait(for: { onDisk(folder + "/notes copy.md") && tree.node(at: folder + "/notes copy.md") != nil }) else { return fail("Duplicate did not create notes copy.md") }

        tree.beginCreate(in: folder, isDirectory: false)
        await settle(seconds: 0.8)
        let rows = tree.visibleRows.map(\.node.path)
        guard rows.contains(folder + "/" + FileTreeModel.draftName) else { return fail("no blank row to name the new file in") }
        let captured = capture(screenshot)
        _ = note("created, renamed and duplicated files in \(folder)")
        return captured
    }

    /// Distinct temporary foreground colours in the first 8000 characters of the editor.
    private func editorTemporaryColors() -> Set<String> {
        func find(_ view: NSView) -> CodeTextView? {
            if let textView = view as? CodeTextView { return textView }
            for subview in view.subviews { if let found = find(subview) { return found } }
            return nil
        }
        guard let content = mainWindow()?.contentView, let textView = find(content), let layoutManager = textView.layoutManager else { return [] }
        let limit = min(textView.string.utf16.count, 8000)
        var colors: Set<String> = []
        var index = 0
        while index < limit {
            var range = NSRange()
            let attributes = layoutManager.temporaryAttributes(atCharacterIndex: index, effectiveRange: &range)
            if let color = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB) {
                colors.insert(String(format: "%.3f %.3f %.3f", color.redComponent, color.greenComponent, color.blueComponent))
            }
            index = max(NSMaxRange(range), index + 1)
        }
        return colors
    }

    /// The profile page's Account tab with a sample signed-in account (held
    /// in memory only), beside the inspector at its default width, then with
    /// the inspector as wide as it goes so the tab column turns icon-only.
    /// Restores the account, tab and inspector afterwards.
    private func profilePage(screenshot: String, compact: String) async -> Bool {
        let previous = (item: appState.sidebarItem, tab: appState.preferences.settingsTab, visible: appState.inspectorVisible, width: appState.inspectorWidth)
        let gateway = appState.gateway
        let saved = (account: gateway.account, usage: gateway.usage, refreshed: gateway.lastRefreshed)
        defer {
            gateway.account = saved.account
            gateway.usage = saved.usage
            gateway.lastRefreshed = saved.refreshed
            appState.preferences.settingsTab = previous.tab
            appState.inspectorWidth = previous.width
            appState.inspectorVisible = previous.visible
            appState.sidebarItem = previous.item
        }
        if gateway.account == nil {
            gateway.account = GatewayAccount(id: 1, username: "selftest", displayName: "Self Test", email: "selftest@example.com", group: "default", quota: 12_345_000, usedQuota: 4_200_000, requestCount: 1_284, token: nil, billingPreference: nil, subscriptions: nil)
            let today = Calendar.current.startOfDay(for: Date())
            let rows = (0..<200).compactMap { back -> GatewayUsageRow? in
                guard back % 3 != 1, let day = Calendar.current.date(byAdding: .day, value: -back, to: today) else { return nil }
                return GatewayUsageRow(createdAt: Int64(day.timeIntervalSince1970) + 36_000, modelName: back % 2 == 0 ? "gpt-4.1" : "claude-sonnet-4.5", project: "context-agent", count: back % 5 + 1, quota: (back * 37 % 600 + 50) * 500, tokenUsed: back * 911 % 20_000 + 300)
            }
            gateway.usage = UsageBreakdown.byRange(report: GatewayUsageReport(startTimestamp: 0, endTimestamp: Int64(Date().timeIntervalSince1970), rows: rows))
            gateway.lastRefreshed = Date()
        }
        appState.preferences.settingsTab = SettingsTab.account.rawValue
        appState.inspectorVisible = true
        appState.inspectorWidth = Theme.Metrics.inspectorWidth
        appState.sidebarItem = .account
        await settle(seconds: 0.6)
        guard capture(screenshot) else { return false }
        appState.inspectorWidth = 10_000
        await settle(seconds: 0.6)
        return capture(compact)
    }

    private func selectTab(_ item: SidebarItem, screenshot: String) async -> Bool {
        appState.sidebarItem = item
        await settle(seconds: 0.6)
        guard appState.sidebarItem == item else { return fail("tab did not switch to \(item.rawValue)") }
        return capture(screenshot)
    }

    // MARK: Screenshots

    /// Renders the main window's content view into a PNG in the output directory.
    private func capture(_ name: String) -> Bool {
        guard let window = mainWindow() else { return fail("no window to capture for \(name)") }
        // The frame view (the content view's superview) also draws the
        // traffic lights over the top bar; fall back to the content view.
        guard let content = window.contentView else { return fail("window has no content view for \(name)") }
        let view = content.superview.flatMap { $0.bounds.size == content.bounds.size ? $0 : nil } ?? content
        window.layoutIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return fail("window content is empty (\(bounds.size)) for \(name)") }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return fail("could not allocate a bitmap for \(name)") }
        view.cacheDisplay(in: bounds, to: rep)
        let composed = Self.compose(main: rep, window: window, contentView: view) ?? rep
        guard let data = composed.representation(using: .png, properties: [:]) else { return fail("could not encode \(name) as PNG") }
        let url = directory.appendingPathComponent(name)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return fail("could not write \(url.path): \(error.localizedDescription)")
        }
        screenshots.append(name)
        current?.screenshot = name
        log("captured \(name) (\(rep.pixelsWide)×\(rep.pixelsHigh) px, \(data.count) bytes)")
        return true
    }

    private func mainWindow() -> NSWindow? {
        let windows = NSApp.windows
        return windows.first { $0.isVisible && !($0 is NSPanel) } ?? windows.first
    }

    /// Draws every other visible window of the app (popovers are separate
    /// windows) over the main window's bitmap at its screen position, back to
    /// front, so a screenshot shows the model picker. Nil when there is none.
    private static func compose(main: NSBitmapImageRep, window: NSWindow, contentView: NSView) -> NSBitmapImageRep? {
        let others = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.contentView != nil }
        guard !others.isEmpty else { return nil }
        let contentOnScreen = window.convertToScreen(contentView.convert(contentView.bounds, to: nil))
        let size = contentView.bounds.size
        guard size.width > 0, size.height > 0,
              let canvas = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: main.pixelsWide, pixelsHigh: main.pixelsHigh, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        canvas.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: canvas) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        // Draw in points: scale the context when it was handed over in pixel units.
        let ctm = context.cgContext.ctm
        if abs(ctm.a - 1) < 0.01, abs(ctm.d) - 1 < 0.01 {
            context.cgContext.scaleBy(x: CGFloat(main.pixelsWide) / size.width, y: CGFloat(main.pixelsHigh) / size.height)
        }
        main.draw(in: NSRect(origin: .zero, size: size))
        var drawn = 0
        for other in others.sorted(by: { $0.orderedIndex > $1.orderedIndex }) {
            guard let frameView = other.contentView?.superview ?? other.contentView else { continue }
            let frame = other.frame
            guard frame.intersects(contentOnScreen), frame.width > 0, frame.height > 0,
                  let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) else { continue }
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            // Screen coordinates have a bottom-left origin; a flipped context counts from the top.
            let y = context.isFlipped ? contentOnScreen.maxY - frame.maxY : frame.minY - contentOnScreen.minY
            let origin = NSPoint(x: frame.minX - contentOnScreen.minX, y: y)
            // Over, not instead: the panels are see-through round their cards.
            rep.draw(in: NSRect(origin: origin, size: frame.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            drawn += 1
        }
        NSGraphicsContext.restoreGraphicsState()
        return drawn > 0 ? canvas : nil
    }

    // MARK: Result

    private func writeResult(ok: Bool) {
        let items = chat?.transcript.items ?? []
        let result = UITestDriver.Result(
            ok: ok,
            steps: steps,
            transcriptItems: items.count,
            transcript: items.map(Self.label(for:)),
            error: error,
            screenshots: screenshots,
            directory: directory.path,
            project: projectRoot,
            finishedAt: ISO8601DateFormatter().string(from: Date())
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let data = try encoder.encode(result)
            try data.write(to: directory.appendingPathComponent("result.json"), options: .atomic)
            log("wrote \(directory.appendingPathComponent("result.json").path)")
        } catch {
            log("could not write result.json: \(error.localizedDescription)")
        }
    }

    private func stopBackend() async {
        // Remote hosts first: their `ssh` children must not outlive the app.
        for host in appState.hosts.hosts where appState.remotes[host.id]?.client.isRunning == true {
            await appState.disconnect(host)
            log("disconnected \(host.displayName)")
        }
        guard appState.backend.state != .stopped else { return }
        let backend = appState.backend
        let stopper = Task { @MainActor in await backend.stop() }
        let deadline = Date().addingTimeInterval(UITestDriver.shutdownTimeout)
        while Date() < deadline, backend.state != .stopped {
            await sleep(nanoseconds: UITestDriver.pollInterval)
        }
        if backend.state != .stopped {
            stopper.cancel()
            log("backend did not stop within \(Int(UITestDriver.shutdownTimeout)) s; exiting anyway")
        } else {
            log("backend stopped")
        }
    }

    // MARK: Helpers

    /// Records a detail on the current step and returns true.
    private func note(_ detail: String) -> Bool {
        current?.detail = detail
        return true
    }

    /// Records a failure detail on the current step and returns false.
    private func fail(_ detail: String) -> Bool {
        current?.detail = detail
        current?.ok = false
        return false
    }

    private func settle(seconds: TimeInterval = 0.4) async {
        await sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func sleep(nanoseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: nanoseconds)
    }

    private func log(_ message: String) {
        let stamp = String(format: "%7.2fs", Date().timeIntervalSince(startedAt))
        FileHandle.standardError.write(Data("[autotest \(stamp)] \(message)\n".utf8))
    }

    /// Nearest ancestor of the bundle or the current directory holding `Cargo.toml`, else the current directory.
    private static func defaultProjectURL() -> URL {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        for start in [Bundle.main.bundleURL, cwd] {
            var dir = start.standardizedFileURL
            var guardCount = 0
            while guardCount < 64 {
                guardCount += 1
                if fm.fileExists(atPath: dir.appendingPathComponent("Cargo.toml").path) { return dir }
                let parent = dir.deletingLastPathComponent()
                if parent.path == dir.path { break }
                dir = parent
            }
        }
        return cwd
    }

    private static func describe(_ status: ChatStatus) -> String {
        switch status {
        case .idle: return "idle"
        case .loadingHistory: return "loadingHistory"
        case .running(let p): return "running(\(p.state.rawValue.lowercased()), step \(p.step))"
        case .finished(let s): return "finished(\(s.rawValue))"
        }
    }

    private static func label(for item: TranscriptItem) -> String {
        switch item {
        case .user(let u): return u.isRuntime ? "user(runtime)" : "user"
        case .assistant: return "assistant"
        case .tools(let g): return "tools(\(g.calls.count))"
        case .agents(let g): return "agents(\(g.agents.count))"
        case .approval(let a): return "approval(\(a.decision?.rawValue ?? "pending"))"
        case .outcome(let o): return "outcome(\(o.outcome.status.rawValue)\(o.summaryRepeatsReply ? ", summary repeats reply" : ""))"
        case .notice(let n): return n.isError ? "notice(error)" : "notice"
        }
    }

    private static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        return flat.count <= limit ? flat : String(flat.prefix(limit)) + "…"
    }
}
