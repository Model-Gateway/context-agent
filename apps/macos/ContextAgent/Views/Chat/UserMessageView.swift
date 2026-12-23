import SwiftUI
import AppKit
import ImageIO

/// Your message: a white card like the input box, at the right, with the
/// files sent along as chips inside and images above it. The time and an
/// Edit pencil show under it on hover, context menu Copy / Resend / Edit
/// message… / Undo from this message…. A very long message is folded. While
/// it is being edited (`chat.editingTurnId`) the card is an editor with
/// Cancel / Send. Runtime-injected messages (`isRuntime`) render as a muted
/// notice instead.
struct UserMessageView: View {
    var turn: UserTurn
    /// Find-in-chat query; matching runs are highlighted.
    var highlight: String?
    /// The chat the message belongs to; nil disables editing (previews).
    var chat: ChatState?

    @Environment(AppState.self) private var appState
    @Environment(\.isCompactChat) private var isCompact
    @State private var hovering = false
    @State private var isUnfolded = false
    @FocusState private var editorFocused: Bool

    init(turn: UserTurn, highlight: String? = nil, chat: ChatState? = nil) {
        self.turn = turn
        self.highlight = highlight
        self.chat = chat
    }

    /// Under the card, over the space to the reply: showing it moves nothing.
    private static let footerHeight: CGFloat = 22
    /// The reply starts this much further away than other rows do.
    private static let extraSpace: CGFloat = 8

    var body: some View {
        if turn.isRuntime {
            NoticeView(item: NoticeItem(lines: [turn.text], date: turn.date), highlight: highlight)
        } else if let chat, chat.editingTurnId == turn.id {
            editor(chat: chat)
                .padding(.bottom, Self.extraSpace)
        } else {
            VStack(alignment: .trailing, spacing: 0) {
                if let prompt = turn.sentPrompt {
                    SentPromptView(prompt: prompt)
                        .padding(.bottom, 8)
                }
                if !turn.images.isEmpty {
                    UserImageStrip(paths: turn.images)
                        .padding(.bottom, 6)
                }
                card
                footer
                    .frame(height: Self.footerHeight)
            }
            .contentShape(Rectangle())
            .onHover { inside in
                withAnimation(.easeOut(duration: 0.12)) { hovering = inside }
            }
            .padding(.bottom, Self.extraSpace - Self.footerHeight)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("You, \(TranscriptTime.clock(turn.date))")
        }
    }

    private var maxWidth: CGFloat { isCompact ? .infinity : ChatMetrics.messageWidth }

    /// Editing needs the persisted message id and an idle project.
    private var canEdit: Bool {
        guard let chat, turn.isRewindable else { return false }
        return appState.canRewind(chat)
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Text(TranscriptTime.clock(turn.date))
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.textTertiary)
            if canEdit {
                Button {
                    if let chat { appState.beginEdit(turn: turn, in: chat) }
                } label: {
                    Image(icon: Icons.edit)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BareButtonStyle())
                .help("Edit this message and send it again (later messages are removed)")
                .accessibilityLabel("Edit message")
            }
        }
        .padding(.trailing, 4)
        .opacity(hovering ? 1 : 0)
        .accessibilityHidden(!hovering)
    }

    // MARK: - Card

    private var card: some View {
        let message = MessageAttachments(turn)
        let folds = highlight == nil && Self.isLong(message.text, compact: isCompact)
        return VStack(alignment: .leading, spacing: 8) {
            if !message.text.isEmpty {
                Text(TranscriptHighlight.attributed(message.text, query: highlight))
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.textPrimary)
                    .lineSpacing(ChatMetrics.lineSpacing)
                    .lineLimit(folds && !isUnfolded ? Self.foldedLines : nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, ChatMetrics.lineInset)
                    .selectableText()
            }
            if folds {
                Button(isUnfolded ? "Show less" : "Show more") { isUnfolded.toggle() }
                    .buttonStyle(BareButtonStyle())
                    .font(.app(size: 13, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            if !message.files.isEmpty {
                ChipFlow(spacing: 6) {
                    ForEach(message.files) { file in
                        MessageFileChip(file: file)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: isCompact ? .infinity : nil, alignment: .leading)
        .chatCard(radius: Theme.Metrics.radiusLarge, shadow: true)
        .rightClickMenu {
            MenuEntry("Copy", icon: Icons.copy) { appState.copyToPasteboard(turn.text) }
            MenuEntry("Resend", icon: Icons.refresh) {
                let turn = turn
                Task { await appState.send(OutgoingPrompt(text: turn.text, images: turn.images, files: turn.files)) }
            }
            if let chat {
                MenuEntry.divider
                MenuEntry("Edit message…", icon: Icons.edit) { appState.beginEdit(turn: turn, in: chat) }
                    .disabled(!canEdit)
                MenuEntry("Undo from this message…", icon: Icons.undo) { appState.undo(from: turn, in: chat) }
                    .disabled(!canEdit)
            }
        }
        .frame(maxWidth: maxWidth, alignment: .trailing)
    }

    private static let foldedLines = 12

    /// Folding has to hide something worth a click: well past `foldedLines`.
    /// Counted from the text; measuring it would lay a huge paste out twice.
    static func isLong(_ text: String, compact: Bool) -> Bool {
        guard text.utf8.count > 300 || text.contains("\n") else { return false }
        let columns = compact ? 44 : 60
        var lines = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            lines += max(1, (line.utf8.count + columns - 1) / columns)
            if lines > foldedLines + 5 { return true }
        }
        return false
    }

    // MARK: - Editor

    /// The card as an editor: Esc cancels, ⌘⏎ (or Send) asks keep-or-revert and re-sends.
    private func editor(chat: ChatState) -> some View {
        @Bindable var chat = chat
        return VStack(alignment: .trailing, spacing: 8) {
            TextEditor(text: $chat.editingText)
                .font(Theme.Font.body)
                .lineSpacing(ChatMetrics.lineSpacing)
                .foregroundStyle(Theme.textPrimary)
                .scrollContentBackground(.hidden)
                .focused($editorFocused)
                .frame(minHeight: 56, maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9)
                .padding(.vertical, 10)
                .chatCard(radius: Theme.Metrics.radiusLarge, stroke: Theme.accent, shadow: true)
                .onExitCommand { appState.cancelEdit(in: chat) }
            HStack(spacing: 8) {
                Text("Sending removes the reply and everything after it.")
                    .font(Theme.Font.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel") { appState.cancelEdit(in: chat) }
                    .buttonStyle(.bar)
                Button("Send") { appState.submitEdit(in: chat) }
                    .buttonStyle(AppButtonStyle(kind: .primary, height: 28))
                    .disabled(chat.editingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send the edited message (⌘⏎)")
            }
        }
        .frame(maxWidth: isCompact ? .infinity : 520, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .onAppear { editorFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing your message")
    }
}

// MARK: - Attached files

/// A file sent with a message; a click opens it in the editor (one from
/// outside the project shows in Finder).
private struct MessageFileChip: View {
    let file: MessageAttachments.File

    @Environment(\.fileReferences) private var project
    @State private var hovering = false

    private var isInProject: Bool { project != nil && !file.path.hasPrefix("/") }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Image(icon: file.isDirectory ? Icons.folder : Icons.fileType(file.path))
                    .font(.system(size: 10.5))
                    .accessibilityHidden(true)
                Text(verbatim: file.name)
                    .font(Theme.Font.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
            .padding(.leading, 7)
            .padding(.trailing, 8)
            .frame(height: 24)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(BareButtonStyle())
        .onHover { hovering = $0 }
        .help(file.path)
        .rightClickMenu {
            if isInProject, !file.isDirectory {
                MenuEntry("Open in Editor", icon: Icons.editor) { project?.perform(file.path, .openInEditor) }
            }
            MenuEntry("Reveal in Finder", icon: Icons.reveal, action: reveal)
            MenuEntry("Copy path", icon: Icons.copy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
        .accessibilityLabel("Attached \(file.isDirectory ? "folder" : "file") \(file.name)")
    }

    private func open() {
        if isInProject, !file.isDirectory {
            project?.perform(file.path, NSEvent.modifierFlags.contains(.command) ? .openWithEditor : .openInEditor)
        } else {
            reveal()
        }
    }

    private func reveal() {
        if isInProject {
            project?.perform(file.path, .revealInFinder)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
        }
    }
}

/// Wraps its children into rows; one wider than the row is cut to it.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, arrange(width: bounds.width, subviews: subviews).frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = []
        var origin = CGPoint.zero
        var rowHeight: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if origin.x > 0, origin.x + size.width > width + 0.5 {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
                rowHeight = 0
            }
            frames.append(CGRect(origin: origin, size: size))
            origin.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0), frames)
    }
}

// MARK: - Images

/// The images sent with a user message, as thumbnails above the card:
/// click opens one in the default viewer. A file deleted since (pasted images
/// are pruned after a month) shows a placeholder.
private struct UserImageStrip: View {
    let paths: [String]

    var body: some View {
        ChipFlow(spacing: 6) {
            ForEach(paths, id: \.self) { path in
                UserImageThumbnail(path: path)
            }
        }
        .frame(maxWidth: ChatMetrics.messageWidth, alignment: .trailing)
    }
}

private struct UserImageThumbnail: View {
    let path: String

    static let height: CGFloat = 96

    @State private var image: NSImage?
    @State private var missing = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Metrics.radiusSmall, style: .continuous)
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: Self.height * 2, maxHeight: Self.height)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Theme.border, lineWidth: 1))
                    .onTapGesture { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
                    .help(path)
            } else {
                shape.fill(Theme.surfaceRaised)
                    .overlay {
                        if missing {
                            Image(icon: "image")
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                    .frame(width: Self.height, height: Self.height)
                    .help(missing ? "The image is no longer available" : path)
            }
        }
        .accessibilityLabel(missing ? "Image, no longer available" : "Image \((path as NSString).lastPathComponent)")
        .task(id: path) {
            let url = URL(fileURLWithPath: path)
            let loaded = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(Self.height * 4),
                ]
                guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }.value
            image = loaded
            missing = loaded == nil
        }
    }
}
