import SwiftUI

/// The slim strip attached under the composer's card: which project and
/// branch the agent works in, each with a menu to switch
/// (`ProjectMenu`, `BranchMenu`), the index while it is being built or has
/// failed, and at the right how much the agent may do on its own
/// (`PermissionProfileOption.menu`). In the editor's side pane the project's
/// name is on screen already, so only its branch shows.
struct ComposerStrip: View {
    @Environment(AppState.self) private var appState
    @Environment(\.isCompactChat) private var isCompact
    let project: ProjectState
    /// The home screen's composer; a chat's is at the bottom of the window
    /// and opens its menus upwards.
    let isHome: Bool

    @State private var namesBranch = false

    static let height: CGFloat = 36

    var body: some View {
        HStack(spacing: 2) {
            if !isCompact {
                MenuButton(above: !isHome, width: 240) {
                    ProjectMenu.entries(project: project, isHome: isHome, appState: appState)
                } label: {
                    item(project.isRemote ? Icons.remoteProject : Icons.folder, project.name)
                }
                .hoverHighlight(radius: 6)
                .help("\(project.locationLabel) · switch projects")
                .accessibilityLabel("Working in \(project.name), switch projects")
            }
            if project.isGitRepository {
                let branch = project.branch.flatMap { $0.isEmpty ? nil : $0 }
                MenuButton(above: !isHome, width: 240) {
                    BranchMenu.entries(project: project, appState: appState) { namesBranch = true }
                } label: {
                    item(project.isWorktree ? Icons.worktree : Icons.branch, branch ?? "No branch")
                }
                .disabled(project.gitBusy != nil)
                .hoverHighlight(radius: 6)
                .help((branch.map { "Branch \($0)" } ?? "Not on a branch") + (project.isWorktree ? ", in its own worktree" : "") + " · switch branches")
                .accessibilityLabel("On \(branch ?? "no branch"), switch branches")
                // The list has to be there when the menu opens.
                .task(id: [project.id, branch]) { await appState.loadBranches(project) }
                .onHover { if $0 { Task { await appState.loadBranches(project) } } }
                .sheet(isPresented: $namesBranch) { NewBranchSheet(project: project).environment(appState) }
            }
            index
                .padding(.leading, 6)
            Spacer(minLength: 0)
            permissions
        }
        .padding(.leading, 10)
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project and permissions")
    }

    private func item(_ icon: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(icon: icon)
                .font(.system(size: 10.5))
                .frame(width: 13)
            Text(verbatim: title)
                .font(Theme.Font.caption)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 6)
        .frame(height: 24)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    /// Nothing once the index is ready.
    @ViewBuilder private var index: some View {
        if project.isIndexing {
            HStack(spacing: 6) {
                ProgressRing(fraction: project.indexFraction, size: 11, lineWidth: 1.5, tint: Theme.textTertiary)
                if !isCompact {
                    Text(verbatim: project.indexSummary)
                        .font(Theme.Font.caption)
                        .monospacedDigit()
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .help("\(project.indexSummary) · the agent can already work")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(project.indexSummary)
        } else if project.hasIndexError {
            Button {
                Task { await appState.rebuildIndex() }
            } label: {
                HStack(spacing: 6) {
                    Image(icon: Icons.warning)
                        .font(.system(size: 10.5))
                        .frame(width: 13)
                    if !isCompact {
                        Text("Indexing failed. Try again")
                            .font(Theme.Font.caption)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(Theme.warning)
                .contentShape(Rectangle())
            }
            .buttonStyle(BareButtonStyle())
            .help("\(project.indexSummary) · click to rebuild the index")
            .accessibilityLabel("Indexing failed, rebuild the index")
        }
    }

    /// Ask · Auto · Bypass, the last tinted as a warning.
    private var permissions: some View {
        let profile = project.info.permissionProfile
        let label = AppState.approvalModeLabel(profile)
        return MenuButton(alignment: .trailing, above: !isHome, width: 300) {
            PermissionProfileOption.menu(appState: appState)
        } label: {
            HStack(spacing: 6) {
                Image(icon: PermissionProfileOption.systemImage(for: profile))
                    .font(.system(size: 10.5))
                    .frame(width: 13)
                Text(label)
                    .font(Theme.Font.caption)
                    .lineLimit(1)
                Image(icon: Icons.chevronDown)
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 11)
            }
            .foregroundStyle(profile == PermissionProfileOption.bypass.id ? Theme.warning : Theme.textSecondary)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .hoverHighlight(radius: 6)
        .fixedSize()
        .help("What the agent may do without asking")
        .accessibilityLabel("Permissions \(label)")
    }
}
