import SwiftUI

extension View {
    /// The transcript's white cards (your messages, changed files, an
    /// approval): the same surface, hairline and soft shadow as the input box.
    func chatCard(radius: CGFloat = Theme.Metrics.radius, stroke: Color = Theme.borderStrong, shadow: Bool = false) -> some View {
        modifier(ChatCardModifier(radius: radius, stroke: stroke, shadow: shadow))
    }
}

private struct ChatCardModifier: ViewModifier {
    let radius: CGFloat
    let stroke: Color
    let shadow: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                // The shadows belong to the shape: on the content they would
                // be drawn again for every change of the text.
                shape.fill(Theme.surface)
                    .shadow(color: .black.opacity(shadow ? 0.04 : 0), radius: 1, y: 1)
                    .shadow(color: .black.opacity(shadow ? 0.03 : 0), radius: 5, y: 3)
            }
            .overlay(shape.strokeBorder(stroke, lineWidth: 1))
    }
}

enum ChatMetrics {
    /// Between the rows of the transcript.
    static let spacing: CGFloat = 14
    /// Your messages are at most this wide (all of a narrow chat).
    static let messageWidth: CGFloat = 440
    /// The transcript's text: 14 pt on a 22 pt line. `lineSpacing` leaves the
    /// first line's share above and the last one's below to `lineInset`.
    static let lineSpacing: CGFloat = 5
    static let lineInset: CGFloat = 2.5

    static func margin(compact: Bool) -> CGFloat { compact ? 16 : 24 }
}

/// The files a message was sent with. The composer appends them to the text
/// as a list for the model (`ComposerAttachment.prompt`); the card shows them
/// as chips instead.
struct MessageAttachments: Equatable {
    var text: String
    var files: [File] = []

    struct File: Identifiable, Equatable {
        var path: String
        var name: String
        var isDirectory = false
        var id: String { path }
    }

    init(_ turn: UserTurn) {
        text = turn.text
        let marker = "Attached files:\n"
        if let range = text.range(of: marker, options: .backwards),
           range.lowerBound == text.startIndex || text[..<range.lowerBound].hasSuffix("\n\n") {
            let lines = text[range.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
            if !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix("- ") && $0.count > 2 }) {
                files = lines.map { line in
                    var path = String(line.dropFirst(2))
                    let isDirectory = path.hasSuffix("/")
                    if isDirectory { path.removeLast() }
                    path = path.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    return File(path: path, name: path.hasPrefix("/") ? (path as NSString).lastPathComponent : path, isDirectory: isDirectory)
                }
                text = String(text[..<range.lowerBound]).trimmingCharacters(in: .newlines)
            }
        }
        // Pasted documents travel as content only.
        for file in turn.files where !files.contains(where: { file.path == $0.path || file.path.hasSuffix("/" + $0.path) }) {
            files.append(File(path: file.path, name: PastedFiles.contains(URL(fileURLWithPath: file.path)) ? "Pasted document" : file.name))
        }
    }
}
