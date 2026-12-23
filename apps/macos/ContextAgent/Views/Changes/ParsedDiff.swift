import Foundation

/// A parsed unified diff. Plain data; built once per diff text.
struct ParsedDiff: Equatable {
    enum LineKind: Equatable {
        case context, addition, deletion, noNewline
    }

    struct Line: Identifiable, Equatable {
        let id: Int
        let kind: LineKind
        let oldNumber: Int?
        let newNumber: Int?
        /// Tabs expanded; empty lines carry a single space so rows keep their height.
        let displayText: String

        var marker: String {
            switch kind {
            case .context: return " "
            case .addition: return "+"
            case .deletion: return "−"
            case .noNewline: return "\\"
            }
        }
    }

    struct Hunk: Identifiable, Equatable {
        /// Global hunk index across files (collapse threshold).
        let id: Int
        let header: String
        var lines: [Line] = []

        /// "Lines 12–21, impl App": the lines after the change (before it
        /// for a deletion) and what git names as their surroundings.
        func label(in path: String) -> String {
            var numbers = lines.compactMap(\.newNumber)
            if numbers.isEmpty { numbers = lines.compactMap(\.oldNumber) }
            var text = "Changes"
            if let first = numbers.first, let last = numbers.last {
                text = first == last ? "Line \(first)" : "Lines \(first)–\(last)"
            }
            // In prose git quotes whatever line comes before.
            let isProse = ["", "md", "markdown", "txt", "rst", "log", "csv"].contains((path as NSString).pathExtension.lowercased())
            if !isProse, let end = header.dropFirst(2).range(of: "@@") {
                let context = header[end.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " #"))
                if !context.isEmpty { text += ", " + context }
            }
            return text
        }
    }

    struct File: Identifiable, Equatable {
        let id: Int
        var oldPath: String?
        var newPath: String?
        var isNew = false
        var isDeleted = false
        var isBinary = false
        /// The backend cut the diff (or the new file) short.
        var isTruncated = false
        var renamedFrom: String?
        var hunks: [Hunk] = []
        var additions = 0
        var deletions = 0

        var displayPath: String { newPath ?? oldPath ?? "file" }
        var lineCount: Int { hunks.reduce(0) { $0 + $1.lines.count } }

        /// A new, untracked file as a diff: every line added.
        static func added(path: String, content: String, truncated: Bool) -> File {
            var file = File(id: 0, newPath: path, isNew: true, isTruncated: truncated)
            var parts = content.split(separator: "\n", omittingEmptySubsequences: false)
            if parts.last?.isEmpty == true { parts.removeLast() }
            guard !parts.isEmpty else { return file }
            let lines = parts.enumerated().map { index, raw in
                Line(id: index, kind: .addition, oldNumber: nil, newNumber: index + 1, displayText: ParsedDiff.display(raw.hasSuffix("\r") ? raw.dropLast() : raw))
            }
            file.hunks = [Hunk(id: 0, header: "@@ -0,0 +1,\(lines.count) @@", lines: lines)]
            file.additions = lines.count
            return file
        }
    }

    var files: [File] = []
    var additions = 0
    var deletions = 0
    var hunkCount = 0
    var maxLineNumber = 0
    /// Longest line in UTF-8 bytes (a cheap proxy for rendered width).
    var maxLineLength = 0

    var isEmpty: Bool { files.isEmpty }

    static func parse(_ text: String) -> ParsedDiff {
        var result = ParsedDiff()
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false)
        if parts.last?.isEmpty == true { parts.removeLast() }

        var current: File?
        var hunk: Hunk?
        var oldLine = 0
        var newLine = 0
        var nextLineId = 0
        /// In a merge conflict's combined diff, whose format is another one.
        var skipping = false

        func closeHunk() {
            if let open = hunk {
                current?.hunks.append(open)
                hunk = nil
            }
        }
        func closeFile() {
            closeHunk()
            if let file = current {
                result.files.append(file)
                current = nil
            }
        }

        for raw in parts {
            var line = raw
            if line.hasSuffix("\r") { line = line.dropLast() }

            if line.hasPrefix("diff --cc ") || line.hasPrefix("diff --combined ") {
                closeFile()
                skipping = true
                continue
            }
            if line.hasPrefix("diff --git ") {
                closeFile()
                skipping = false
                var file = File(id: result.files.count)
                let rest = line.dropFirst("diff --git ".count)
                if let split = rest.range(of: " b/") {
                    file.oldPath = stripPrefix(String(rest[..<split.lowerBound]), "a/")
                    file.newPath = String(rest[split.upperBound...])
                } else {
                    file.newPath = String(rest)
                }
                current = file
                continue
            }

            if skipping { continue }

            if line.hasPrefix("@@") {
                closeHunk()
                if current == nil { current = File(id: result.files.count) }
                let starts = hunkStarts(line)
                oldLine = starts.old
                newLine = starts.new
                hunk = Hunk(id: result.hunkCount, header: String(line))
                result.hunkCount += 1
                continue
            }

            if hunk == nil {
                // File header area (or a diff without `diff --git`).
                if current == nil {
                    if line.isEmpty { continue }
                    current = File(id: result.files.count)
                }
                if line.hasPrefix("--- ") {
                    let path = String(line.dropFirst(4))
                    if path == "/dev/null" { current?.isNew = true } else { current?.oldPath = stripPrefix(path, "a/") }
                } else if line.hasPrefix("+++ ") {
                    let path = String(line.dropFirst(4))
                    if path == "/dev/null" { current?.isDeleted = true } else { current?.newPath = stripPrefix(path, "b/") }
                } else if line.hasPrefix("new file mode") {
                    current?.isNew = true
                } else if line.hasPrefix("deleted file mode") {
                    current?.isDeleted = true
                } else if line.hasPrefix("rename from ") {
                    current?.renamedFrom = String(line.dropFirst("rename from ".count))
                } else if line.hasPrefix("rename to ") {
                    current?.newPath = String(line.dropFirst("rename to ".count))
                } else if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") {
                    current?.isBinary = true
                }
                continue
            }

            guard var open = hunk else { continue }
            let entry: Line
            if line.hasPrefix("\\") {
                entry = Line(id: nextLineId, kind: .noNewline, oldNumber: nil, newNumber: nil, displayText: display(line[...]))
            } else if line.hasPrefix("+") {
                entry = Line(id: nextLineId, kind: .addition, oldNumber: nil, newNumber: newLine, displayText: display(line.dropFirst()))
                newLine += 1
                result.additions += 1
                current?.additions += 1
            } else if line.hasPrefix("-") {
                entry = Line(id: nextLineId, kind: .deletion, oldNumber: oldLine, newNumber: nil, displayText: display(line.dropFirst()))
                oldLine += 1
                result.deletions += 1
                current?.deletions += 1
            } else {
                let body = line.hasPrefix(" ") ? line.dropFirst() : line[...]
                entry = Line(id: nextLineId, kind: .context, oldNumber: oldLine, newNumber: newLine, displayText: display(body))
                oldLine += 1
                newLine += 1
            }
            nextLineId += 1
            result.maxLineNumber = max(result.maxLineNumber, oldLine, newLine)
            result.maxLineLength = max(result.maxLineLength, entry.displayText.utf8.count)
            open.lines.append(entry)
            hunk = open
        }
        closeFile()
        return result
    }

    /// `@@ -12,7 +12,8 @@` → (12, 12); missing numbers default to 1.
    private static func hunkStarts(_ line: Substring) -> (old: Int, new: Int) {
        var old = 1
        var new = 1
        for token in line.split(separator: " ") {
            if token.hasPrefix("-"), old == 1, let value = Int(token.dropFirst().split(separator: ",").first ?? "") {
                old = value
            } else if token.hasPrefix("+"), new == 1, let value = Int(token.dropFirst().split(separator: ",").first ?? "") {
                new = value
            }
        }
        return (old, new)
    }

    private static func stripPrefix(_ path: String, _ prefix: String) -> String {
        path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    fileprivate static func display(_ text: Substring) -> String {
        if text.isEmpty { return " " }
        if text.contains("\t") { return text.replacingOccurrences(of: "\t", with: "    ") }
        return String(text)
    }
}
