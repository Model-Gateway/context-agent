import Foundation

/// Keeps the list of lines that differ from the last commit for one open
/// file, while it is edited. The backend has no call for a file's committed
/// text, but `git/diff` says how the file on disk got away from it, so that
/// is undone on what `file/read` returns (`CommittedFile`). It works the
/// same for a project on another machine.
///
/// No marks: outside a git repository or before its first commit, for a file
/// the last commit does not have (untracked, ignored, just added; as in VS
/// Code), in a merge conflict, and above `maxBytes`.
@MainActor
final class ChangeTracker {
    /// Above this the file is left alone; `file/read` opens less than that for editing.
    nonisolated static let maxBytes = 1_000_000

    private(set) var changes: [LineChange] = []
    private(set) var committed: CommittedText?
    var onChange: () -> Void = {}

    private let document: EditorDocument
    /// What the committed text was fetched for: another commit, another
    /// state in git or other contents on disk ask for a new look.
    private struct Source: Equatable {
        var head: String
        var status: String?
        var hash: String?
    }
    private var source: Source?
    private var notInCommit = false
    private var fetch: Task<Void, Never>?
    private var comparison: Task<Void, Never>?
    /// `changes` describe an older text.
    private(set) var isStale = false

    init(document: EditorDocument) {
        self.document = document
    }

    deinit {
        fetch?.cancel()
        comparison?.cancel()
    }

    // MARK: The committed text

    /// Called on every update of the view: fetches when there is a reason to.
    func follow(_ project: ProjectState) {
        guard project.isGitRepository, let head = project.gitStatus?.head, !document.truncated, !document.loading else {
            source = nil
            forget()
            return
        }
        let status = project.gitStatus?.files.first { $0.path == document.path }?.status
        let new = Source(head: head, status: status, hash: document.hash)
        guard new != source else { return }
        let sameCommit = new.head == source?.head
        source = new
        if !sameCommit { notInCommit = false }
        // Untracked, added, renamed or copied: the commit has no file of this name.
        guard !notInCommit, !(status ?? "").contains(where: { "?ARC".contains($0) }) else {
            forget()
            return
        }
        fetch?.cancel()
        let backend = project.backend, projectId = project.id, path = document.path
        fetch = Task { [weak self] in
            // The file can change between the calls; what they say then does not fit together.
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(nanoseconds: 700_000_000) }
                guard !Task.isCancelled else { return }
                let file = await CommittedFile.read(path, projectId: projectId, backend: backend)
                guard !Task.isCancelled, let self else { return }
                switch file {
                case .unknown:
                    continue
                case .absent:
                    notInCommit = true
                    forget()
                case .text(let committed, let isChanged):
                    // Git reports no change for an ignored file either: then
                    // the "committed" text is another one after each save.
                    if sameCommit, !isChanged, let known = self.committed, known.text != committed.text {
                        notInCommit = true
                        forget()
                    } else {
                        self.committed = committed
                        textChanged(wait: false)
                    }
                }
                return
            }
            self?.forget()
        }
    }

    private func forget() {
        fetch?.cancel()
        comparison?.cancel()
        committed = nil
        isStale = false
        guard !changes.isEmpty else { return }
        changes = []
        onChange()
    }

    // MARK: The edited text

    /// Compares again, a moment after the last keystroke. Until then the
    /// marks below the edit move along with their lines.
    func textChanged(wait: Bool = true, line: Int = 0, inserted: Int = 0) {
        comparison?.cancel()
        guard let committed else { return }
        let text = document.text
        guard text.utf8.count <= Self.maxBytes else {
            changes = []
            return onChange()
        }
        isStale = true
        if inserted != 0 {
            changes = changes.map { Self.move($0, by: inserted, at: line) }
            onChange()
        }
        comparison = Task { [weak self] in
            if wait { try? await Task.sleep(nanoseconds: 120_000_000) }
            guard !Task.isCancelled else { return }
            let changes = await Task.detached(priority: .userInitiated) { committed.changes(in: TextLines(text)) }.value
            guard !Task.isCancelled else { return }
            self?.take(changes)
        }
    }

    /// The marks as of now, for a click that comes before the comparison.
    func compareNow() {
        guard isStale, let committed else { return }
        comparison?.cancel()
        take(committed.changes(in: TextLines(document.text)))
    }

    private func take(_ new: [LineChange]) {
        isStale = false
        guard new != changes else { return }
        changes = new
        onChange()
    }

    private static func move(_ change: LineChange, by delta: Int, at line: Int) -> LineChange {
        var change = change
        if change.lines.lowerBound > line {
            let start = max(line, change.lines.lowerBound + delta)
            change.lines = start..<(start + change.lines.count)
        } else if change.lines.contains(line) {
            change.lines = change.lines.lowerBound..<max(change.lines.lowerBound + 1, change.lines.upperBound + delta)
        }
        return change
    }
}

/// The committed text of a file, worked out from its diffs.
enum CommittedFile: Sendable {
    /// `isChanged`: git sees a difference from the file on disk.
    case text(CommittedText, isChanged: Bool)
    /// The commit has no such file.
    case absent
    /// The diffs do not fit the file (it changed meanwhile), or tell nothing.
    case unknown

    static func read(_ path: String, projectId: String, backend: BackendClient) async -> CommittedFile {
        // Taken literally, or `[id].tsx` would match other files as well.
        let literal = ":(literal)" + path
        let maxBytes = ChangeTracker.maxBytes
        guard let before = try? await backend.fileRead(projectId: projectId, path: path, maxBytes: maxBytes), !before.truncated else { return .unknown }
        async let working = backend.gitDiff(projectId: projectId, path: literal, staged: false)
        async let staged = backend.gitDiff(projectId: projectId, path: literal, staged: true)
        guard let (working, staged) = try? await (working, staged), !working.truncated, !staged.truncated else { return .unknown }
        // An agent at work may have written it since: not every difference
        // shows in the lines the diffs quote.
        guard let file = try? await backend.fileRead(projectId: projectId, path: path, maxBytes: maxBytes), file.hash == before.hash else { return .unknown }
        return await Task.detached(priority: .userInitiated) {
            undo([working.diff, staged.diff], on: file.content)
        }.value
    }

    /// Takes back the file's unstaged changes, then its staged ones. The app's
    /// `ParsedDiff` is made for display (it expands tabs); this needs the
    /// lines as they are.
    static func undo(_ diffs: [String], on text: String) -> CommittedFile {
        // Git compares with its own line ends where the file has Windows ones.
        var lines = lines(of: text)
        for diff in diffs where !diff.isEmpty {
            switch undo(Self.lines(of: diff), on: lines) {
            case .text(let previous): lines = previous
            case .absent: return .absent
            case .unknown: return .unknown
            }
        }
        return .text(CommittedText(String(decoding: lines.joined(), as: UTF8.self)), isChanged: diffs.contains { !$0.isEmpty })
    }

    private typealias Line = ArraySlice<UInt8>
    private enum Step { case text([Line]), absent, unknown }

    /// Each with its "\n", which only the last can lack.
    private static func lines(of text: String) -> [Line] {
        let bytes = Array(text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal).utf8)
        var lines: [Line] = []
        var start = 0
        for index in bytes.indices where bytes[index] == 0x0A {
            lines.append(bytes[start...index])
            start = index + 1
        }
        if start < bytes.count { lines.append(bytes[start...]) }
        return lines
    }

    private static func undo(_ diff: [Line], on new: [Line]) -> Step {
        var old: [Line] = []
        /// How far `new` has been copied or skipped.
        var position = 0
        /// Lines the open hunk still has.
        var oldLeft = 0, newLeft = 0
        for (index, line) in diff.enumerated() {
            guard oldLeft > 0 || newLeft > 0 else {
                let header = String(decoding: line, as: UTF8.self)
                if header.hasPrefix("new file mode") { return .absent }
                if header.hasPrefix("deleted file mode") || header.hasPrefix("Binary files") || header.hasPrefix("GIT binary") || header.hasPrefix("diff --cc") { return .unknown }
                guard header.hasPrefix("@@ ") else { continue }
                guard let (oldCount, newStart, newCount) = hunk(header) else { return .unknown }
                // A hunk without new lines names the line before it.
                let start = newCount == 0 ? newStart : newStart - 1
                guard start >= position, start <= new.count else { return .unknown }
                old += new[position..<start]
                (position, oldLeft, newLeft) = (start, oldCount, newCount)
                continue
            }
            // "\ No newline at end of file" belongs to the line above it.
            if line.first == UInt8(ascii: "\\") { continue }
            var content = line.dropFirst()
            if index + 1 < diff.count, diff[index + 1].first == UInt8(ascii: "\\") { content = content.dropLast() }
            switch line.first {
            case UInt8(ascii: "-"):
                old.append(content)
                oldLeft -= 1
            case UInt8(ascii: "+"), UInt8(ascii: " "):
                guard position < new.count, new[position] == content else { return .unknown }
                if line.first == UInt8(ascii: " ") {
                    old.append(content)
                    oldLeft -= 1
                }
                position += 1
                newLeft -= 1
            default:
                return .unknown
            }
        }
        guard oldLeft == 0, newLeft == 0 else { return .unknown }
        return .text(old + new[position...])
    }

    /// `@@ -12,7 +12,8 @@`; a missing count is 1.
    private static func hunk(_ header: String) -> (oldCount: Int, newStart: Int, newCount: Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 3, parts[1].hasPrefix("-"), parts[2].hasPrefix("+") else { return nil }
        let old = parts[1].dropFirst().split(separator: ","), new = parts[2].dropFirst().split(separator: ",")
        guard let start = new.first.flatMap({ Int($0) }),
              let oldCount = old.count > 1 ? Int(old[1]) : 1, let newCount = new.count > 1 ? Int(new[1]) : 1 else { return nil }
        return (oldCount, start, newCount)
    }
}
