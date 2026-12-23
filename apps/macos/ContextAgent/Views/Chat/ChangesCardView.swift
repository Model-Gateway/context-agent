import SwiftUI
import AppKit

/// The files a run changed: "3 files changed +64 −5" with Undo and Review,
/// then a row per file. Review opens the Changes page, a row opens its file.
/// Undo is the message's "Undo from this message…" with the same question
/// first (`RewindSheet`: keep or revert the files); it is there only for a
/// run whose message can be undone and whose files were saved beforehand.
struct ChangesCardView: View {
    var paths: [String]
    var run: RunContext?
    var chat: ChatState

    @Environment(AppState.self) private var appState
    @State private var showsAll = false

    private static let shortList = 8

    private struct File: Identifiable {
        let path: String
        let lines: RunContext.LineChanges?
        var id: String { path }
    }

    private var files: [File] {
        paths.map { File(path: $0, lines: run?.changes[$0]) }
    }

    /// Undone, the files go back to how they were before the message.
    private var undoable: UserTurn? {
        guard let prompt = run?.prompt, prompt.isRewindable, prompt.hasSnapshot else { return nil }
        return prompt
    }

    var body: some View {
        let files = files
        // One more than the short list is no longer than "Show 1 more".
        let folds = files.count > Self.shortList + 1
        VStack(spacing: 0) {
            header(files)
            ForEach(folds && !showsAll ? Array(files.prefix(Self.shortList)) : files) { file in
                ChangedFileRow(path: file.path, lines: file.lines) { action in reveal(file.path, action) }
                    .hairline(.top)
            }
            if folds {
                Button {
                    showsAll.toggle()
                } label: {
                    Text(showsAll ? "Show fewer" : "Show \(files.count - Self.shortList) more")
                        .font(Theme.Font.secondary)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BareButtonStyle())
                .hairline(.top)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.radius, style: .continuous))
        .chatCard()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title(files.count))
    }

    private func header(_ files: [File]) -> some View {
        HStack(spacing: 8) {
            Text(title(files.count))
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            // A total only when every file's part of it is known.
            if files.allSatisfy({ $0.lines != nil }) {
                LineCounts(
                    added: files.reduce(0) { $0 + ($1.lines?.added ?? 0) },
                    removed: files.reduce(0) { $0 + ($1.lines?.removed ?? 0) }
                )
            }
            Spacer(minLength: 4)
            if let undoable {
                QuietButton("Undo") { appState.undo(from: undoable, in: chat) }
                    .disabled(!appState.canRewind(chat))
                    .help("Take this turn back: you choose whether the files go back too")
            }
            Button("Review", action: review)
                .buttonStyle(ReviewButtonStyle())
                .help("Show the changes")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 44)
    }

    private func title(_ count: Int) -> String { "\(count) file\(count == 1 ? "" : "s") changed" }

    private func review() {
        if appState.isEditorMode {
            appState.editorPanel = .changes
        } else {
            appState.sidebarItem = .changes
        }
    }

    private func reveal(_ path: String, _ action: PathAction) {
        guard let project = appState.project(for: chat.projectId) ?? appState.selectedProject else { return }
        appState.reveal(path: path, in: project, action: action)
    }
}

/// Icon, name, folder, "+38 −4". Click opens the file in the editor, ⌘-click
/// in the default editor; the context menu offers those plus Show in
/// Changes, Reveal in Finder and Copy path.
private struct ChangedFileRow: View {
    let path: String
    let lines: RunContext.LineChanges?
    let perform: (PathAction) -> Void

    @State private var hovering = false

    private var name: String { (path as NSString).lastPathComponent }
    private var folder: String { (path as NSString).deletingLastPathComponent }

    var body: some View {
        Button {
            perform(NSEvent.modifierFlags.contains(.command) ? .openWithEditor : .openInEditor)
        } label: {
            HStack(spacing: 8) {
                Image(icon: Icons.fileType(path))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 14)
                Text(verbatim: name)
                    .font(Theme.Font.secondary)
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Text(verbatim: folder)
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                if let lines {
                    LineCounts(added: lines.added, removed: lines.removed, weight: .regular)
                        .layoutPriority(2)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(hovering ? Theme.surfaceRaised.opacity(0.6) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .rightClickMenu {
            MenuEntry("Show in Changes", icon: Icons.changes) { perform(.showInChanges) }
            MenuEntry("Open in Editor", icon: Icons.editor) { perform(.openInEditor) }
            MenuEntry("Reveal in Finder", icon: Icons.reveal) { perform(.revealInFinder) }
            MenuEntry("Open in default app", icon: Icons.openFull) { perform(.openWithEditor) }
            MenuEntry.divider
            MenuEntry("Copy path", icon: Icons.copy) { perform(.copyPath) }
        }
        .accessibilityLabel("Changed file \(path)" + (lines.map { ", " + LineCounts.spoken(added: $0.added, removed: $0.removed) } ?? ""))
        .accessibilityHint("Opens the file in the editor")
    }
}

/// A 28 pt button without a border.
struct QuietButton: View {
    let title: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.app(size: 13, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(hovering && isEnabled ? Theme.surfaceRaised : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(BareButtonStyle())
        .onHover { hovering = $0 }
    }
}

/// `.bar` with the card's 13 pt text.
private struct ReviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        configuration.label
            .font(.app(size: 13, weight: .medium))
            .foregroundStyle(Theme.textPrimary)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(configuration.isPressed ? Theme.surfaceRaised : Theme.surface, in: shape)
            .overlay(shape.strokeBorder(Theme.borderStrong, lineWidth: 1))
            .contentShape(shape)
    }
}
