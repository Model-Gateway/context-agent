import Foundation

/// One card of the Changes page: a changed file with its diff. A file that
/// is partly ready to commit has two, one per half.
struct ChangeCard: Identifiable, Equatable {
    enum Content: Equatable {
        case diff(ParsedDiff.File)
        /// Nothing to draw; says why ("Binary file").
        case note(String)
        /// Left out of the bulk load; "Show changes" fetches it.
        case notLoaded
    }

    var path: String
    /// Ready to commit (the index), as opposed to the working tree.
    var staged: Bool
    var code: String
    var content: Content

    var id: String { Self.id(path: path, staged: staged) }

    static func id(path: String, staged: Bool) -> String {
        (staged ? "ready|" : "left|") + path
    }

    var file: ParsedDiff.File? {
        if case .diff(let file) = content { return file }
        return nil
    }

    var additions: Int? { file.map(\.additions) }
    var deletions: Int? { file.map(\.deletions) }

    /// How many untracked files are read, and single diffs fetched, per load.
    static let untrackedLimit = 60
    static let singleDiffLimit = 40
    static let untrackedMaxBytes = 200_000
}

/// Scroll the diffs to a file; `token` makes a repeated click count.
struct ChangeScrollRequest: Equatable {
    var path: String
    var staged: Bool
    var token: Int
}

extension GitFileStatus {
    /// An unresolved merge conflict: cannot be committed until it is staged.
    var isConflicted: Bool { status.contains("U") || status == "AA" || status == "DD" }
    var inIndex: Bool { staged && !isConflicted }
    var inWorkingTree: Bool { !staged || status.count > 1 }

    /// The status letter of one half: `AM` is new in the index, edited after.
    func code(staged half: Bool) -> String {
        if isConflicted { return "U" }
        guard status.count > 1 else { return code }
        return half ? String(status.prefix(1)) : String(status.suffix(1))
    }
}

extension ProjectState {
    /// The cards for the current status: both halves' diffs in one request
    /// each, then what those lack (untracked files, and files past the
    /// backend's size cap). Published in one go, so the page never shows a
    /// half-updated list.
    func loadChangeCards() async {
        guard changesVisible, let status = gitStatus else { return }
        changeCardsGeneration += 1
        let generation = changeCardsGeneration
        do {
            async let ready = parsedDiffs(staged: true, wanted: !status.stagedFiles.isEmpty)
            async let left = parsedDiffs(staged: false, wanted: status.unstagedFiles.contains { $0.code != "?" })
            let (readyFiles, leftFiles) = try await (ready, left)
            var cards: [ChangeCard] = []
            for file in status.files.sorted(by: { $0.path < $1.path }) {
                for staged in [true, false] where staged ? file.inIndex : file.inWorkingTree {
                    let content: ChangeCard.Content
                    if file.isConflicted {
                        content = .note("This file has merge conflicts. Fix them in the editor, then tick the file.")
                    } else if let parsed = (staged ? readyFiles : leftFiles)[file.path] {
                        content = .diff(parsed)
                    } else {
                        content = .notLoaded
                    }
                    cards.append(ChangeCard(path: file.path, staged: staged, code: file.code(staged: staged), content: content))
                }
            }
            var untracked = 0, single = 0
            var missing: [Int] = []
            for (index, card) in cards.enumerated() where card.content == .notLoaded {
                if requestedChangeCards.contains(card.id) {
                    missing.append(index)
                } else if card.code == "?", untracked < ChangeCard.untrackedLimit {
                    untracked += 1
                    missing.append(index)
                } else if card.code != "?", single < ChangeCard.singleDiffLimit {
                    single += 1
                    missing.append(index)
                }
            }
            let wanted = missing.map { cards[$0] }
            let contents = await withTaskGroup(of: (Int, ChangeCard.Content).self) { group in
                for (offset, card) in wanted.enumerated() {
                    group.addTask { (offset, await self.loadContent(of: card)) }
                }
                var out: [Int: ChangeCard.Content] = [:]
                for await (offset, content) in group { out[offset] = content }
                return out
            }
            for (offset, content) in contents { cards[missing[offset]].content = content }
            guard generation == changeCardsGeneration else { return }
            if changeCards != cards { changeCards = cards }
            changeCardsError = nil
        } catch {
            guard generation == changeCardsGeneration else { return }
            changeCardsError = error.localizedDescription
        }
    }

    /// "Show changes" on a card the bulk load left out.
    func showChangeCard(_ card: ChangeCard) async {
        requestedChangeCards.insert(card.id)
        let content = await loadContent(of: card)
        if let index = changeCards?.firstIndex(where: { $0.id == card.id }) {
            changeCards?[index].content = content
        }
    }

    /// Every file of one half by path. A capped diff ends mid-file: its last
    /// file is dropped and fetched on its own.
    private func parsedDiffs(staged: Bool, wanted: Bool) async throws -> [String: ParsedDiff.File] {
        guard wanted else { return [:] }
        let result = try await backend.gitDiff(projectId: id, staged: staged)
        return await Task.detached(priority: .userInitiated) {
            var files = ParsedDiff.parse(result.diff).files
            if result.truncated { _ = files.popLast() }
            return Dictionary(files.map { ($0.displayPath, $0) }, uniquingKeysWith: { first, _ in first })
        }.value
    }

    private func loadContent(of card: ChangeCard) async -> ChangeCard.Content {
        do {
            if card.code == "?" {
                let read = try await backend.fileRead(projectId: id, path: card.path, maxBytes: ChangeCard.untrackedMaxBytes)
                return await Task.detached(priority: .userInitiated) {
                    .diff(ParsedDiff.File.added(path: card.path, content: read.content, truncated: read.truncated))
                }.value
            }
            let result = try await backend.gitDiff(projectId: id, path: card.path, staged: card.staged)
            return await Task.detached(priority: .userInitiated) {
                guard var file = ParsedDiff.parse(result.diff).files.first else { return .note("No text changes.") }
                file.isTruncated = result.truncated
                return .diff(file)
            }.value
        } catch {
            let message = error.localizedDescription
            if message.contains("binary file") { return .note("Binary file.") }
            if message.contains("is a directory") { return .note("A folder with its own git repository.") }
            return .note("Couldn’t show this file: \(message)")
        }
    }
}
