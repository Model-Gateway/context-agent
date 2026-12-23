import SwiftUI

/// The `ctx` process the selected project runs on: the local one, or the one
/// on the project's SSH host.
@MainActor
struct BackendStatus {
    enum State: Equatable {
        case ready, starting, disconnected
        case failed(BackendFailure)
        /// Connected, but the host's ctx is older than the app's.
        case outdated(String)
    }

    var state: State
    var host: SSHHost?
    var remote: RemoteConnection?
    var config: InitializeResult?
    /// "ctx 0.1.8 · connected"
    var label: String

    init(_ appState: AppState) {
        host = appState.selectedProject?.host
        if let host {
            remote = appState.remotes[host.id]
            config = remote?.client.initializeResult
            label = remote?.label ?? "Disconnected"
            switch remote?.state {
            case .connecting: state = .starting
            case .failed(let failure): state = .failed(failure)
            case .ready(let result): state = remote?.isOutdated == true ? .outdated(result.ctxVersion) : .ready
            case .disconnected, nil: state = .disconnected
            }
        } else {
            config = appState.config
            label = appState.connectionLabel
            switch appState.connection {
            case .connecting: state = .starting
            case .failed(let failure): state = .failed(failure)
            case .ready: state = .ready
            }
        }
    }
}

/// Says so at the top of the Run tab when the backend is not healthy, with
/// what helps; nothing at all while it is.
struct BackendSection: View {
    @Environment(AppState.self) private var appState
    var showDetails: () -> Void

    var body: some View {
        let status = BackendStatus(appState)
        if status.state != .ready {
            InspectorSection(spacing: 10) {
                HStack(spacing: 8) {
                    if status.state == .starting {
                        BrailleSpinner(size: 12, tint: Theme.accent)
                    } else {
                        Image(icon: Icons.warning)
                            .font(.system(size: 11.5))
                            .foregroundStyle(isFailure(status) ? Theme.danger : Theme.warning)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: title(status))
                        .font(.app(size: 13, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    InspectorMenu(label: "Backend options") {
                        MenuEntry("Backend details…", icon: Icons.remoteHost, action: showDetails)
                        MenuEntry("Open Settings", icon: Icons.settings) {
                            appState.openSettings(status.host == nil ? .general : .remoteHosts)
                        }
                    }
                }
                if let message = message(status) {
                    InspectorNote(message, tint: Theme.textSecondary)
                }
                if let hint = status.remote?.hint, isFailure(status) {
                    // Not an `InspectorNote`: these run longer than four lines.
                    Text(verbatim: hint)
                        .font(Theme.Font.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .selectableText()
                }
                if status.state != .starting {
                    HStack(spacing: 8) { actions(status) }
                }
            }
        }
    }

    private func isFailure(_ status: BackendStatus) -> Bool {
        if case .failed = status.state { return true }
        return false
    }

    private func title(_ status: BackendStatus) -> String {
        switch status.state {
        case .ready: return ""
        case .starting: return status.host.map { "Connecting to \($0.displayName)…" } ?? "Starting the backend…"
        case .disconnected: return "Disconnected" + (status.host.map { " from \($0.displayName)" } ?? "")
        case .outdated: return "ctx is out of date" + (status.host.map { " on \($0.displayName)" } ?? "")
        case .failed(let failure): return failure.title + (status.host.map { " on \($0.displayName)" } ?? "")
        }
    }

    private func message(_ status: BackendStatus) -> String? {
        switch status.state {
        case .ready, .starting, .disconnected: return nil
        case .outdated(let version): return "The host has \(version), this app is \(Updater.version)."
        case .failed(let failure): return BackendFailurePanel.summary(for: failure)
        }
    }

    @ViewBuilder
    private func actions(_ status: BackendStatus) -> some View {
        if let host = status.host {
            let needsInstall = status.remote?.needsCtx == true
            if case .outdated = status.state {
                installButton("Update ctx", on: host, status: status, kind: .primary)
            } else {
                if needsInstall {
                    installButton("Install ctx", on: host, status: status, kind: .primary)
                }
                Button("Reconnect") {
                    Task { await appState.reconnect(host) }
                }
                .buttonStyle(AppButtonStyle(kind: needsInstall ? .outline : .primary, height: 28))
                .disabled(status.remote?.installing == true)
            }
        } else {
            Button("Retry") {
                Task { await appState.restartBackend() }
            }
            .buttonStyle(AppButtonStyle(kind: .primary, height: 28))
            .disabled(appState.backendStarting)
            Button("Choose binary…") {
                Task { await appState.chooseBackendBinary() }
            }
            .buttonStyle(.bar)
            .disabled(appState.backendStarting)
        }
    }

    private func installButton(_ title: String, on host: SSHHost, status: BackendStatus, kind: AppButtonStyle.Kind) -> some View {
        let installing = status.remote?.installing == true
        return Button {
            Task {
                if case .failure(let error) = await appState.installCtx(on: host) {
                    appState.toasts.show("Could not install ctx on \(host.displayName).", kind: .error, details: error.localizedDescription)
                }
            }
        } label: {
            HStack(spacing: 6) {
                if installing { BrailleSpinner(size: 10, tint: nil) }
                Text(title)
            }
        }
        .buttonStyle(AppButtonStyle(kind: kind, height: 28))
        .disabled(installing || appState.projects(on: host.id).contains { $0.isRunning })
    }
}

// MARK: - Details

/// "Backend details…": what is running, with which settings, and its log.
struct BackendSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// Lines of the log on show; Copy log takes all of it.
    private static let shownLines = 300

    var body: some View {
        let status = BackendStatus(appState)
        let log = logLines(status)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Backend")
                    .font(.app(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: (status.host.map { "\($0.displayName) · " } ?? "") + status.label)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textSecondary)
            }
            VStack(spacing: 8) {
                if case .failed(let failure) = status.state {
                    InspectorNote(failure.detail, tint: Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let config = status.config {
                    if !config.model.name.isEmpty {
                        InspectorRow("Default model", appState.modelDisplayName(config.model.name))
                    }
                    if let project = appState.selectedProject {
                        InspectorRow("Permissions in \(project.name)", AppState.approvalModeLabel(project.info.permissionProfile))
                    }
                    InspectorRow("Data folder", Self.short(config.dataDir))
                    InspectorRow("Settings file", Self.short(config.configFile))
                }
            }
            .truncationMode(.middle)
            logBox(log)
            HStack(spacing: 8) {
                Button("Open Settings") {
                    dismiss()
                    appState.openSettings(status.host == nil ? .general : .remoteHosts)
                }
                .buttonStyle(.outline)
                Spacer(minLength: 0)
                Button("Copy log") { appState.copyToPasteboard(log.joined(separator: "\n")) }
                    .buttonStyle(.outline)
                    .disabled(log.isEmpty)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Theme.sheet)
        .onExitCommand { dismiss() }
    }

    private func logBox(_ log: [String]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return ScrollView(.vertical) {
            Text(verbatim: log.isEmpty ? "Nothing logged yet." : log.suffix(Self.shownLines).joined(separator: "\n"))
                .font(log.isEmpty ? Theme.Font.caption : Theme.Font.monoSmall)
                .foregroundStyle(log.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                .lineSpacing(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .selectableText()
                .padding(12)
        }
        .defaultScrollAnchor(log.isEmpty ? .top : .bottom)
        .frame(height: 200)
        .background(Theme.surfaceSunken, in: shape)
        .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
        .accessibilityLabel("Backend log")
    }

    /// What the app logged about its backends, then the process's own output.
    private func logLines(_ status: BackendStatus) -> [String] {
        let output = (status.host == nil ? appState.backend : status.remote?.client)?.stderrLog ?? []
        return appState.backendLog.map { line in
            let level = line.level.lowercased() == "info" ? "" : "\(line.level.lowercased()): "
            return "\(line.date.formatted(date: .omitted, time: .standard))  \(level)\(line.text)"
        } + output
    }

    private static func short(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}
