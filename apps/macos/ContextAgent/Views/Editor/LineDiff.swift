import Foundation

// Which lines of a file differ from its committed text, for the marks in the
// editor's gutter. Plain values throughout, so it all runs off the main thread.

/// A text cut into the lines the editor shows (and numbers): the breaks are
/// those `NSString.lineRange` knows.
struct TextLines: Sendable {
    let units: [unichar]
    /// UTF-16 offsets where each line starts; always begins with 0.
    let starts: [Int]

    init(_ text: String) {
        let string = text as NSString
        units = Self.units(of: string)
        starts = Self.starts(in: units)
    }

    var count: Int { starts.count }

    static func starts(of string: NSString) -> [Int] {
        starts(in: units(of: string))
    }

    private static func units(of string: NSString) -> [unichar] {
        let length = string.length
        guard length > 0 else { return [] }
        return [unichar](unsafeUninitializedCapacity: length) { buffer, count in
            string.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: length))
            count = length
        }
    }

    private static func starts(in units: [unichar]) -> [Int] {
        var starts = [0]
        units.withUnsafeBufferPointer { units in
            var index = 0
            while index < units.count {
                let unit = units[index]
                index += 1
                if unit == 0x0D, index < units.count, units[index] == 0x0A { index += 1 } // CR LF is one break
                if isBreak(unit) { starts.append(index) }
            }
        }
        return starts
    }

    private static func isBreak(_ unit: unichar) -> Bool {
        unit == 0x0A || unit == 0x0D || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    /// Where the line ends, its break left out.
    func contentEnd(_ line: Int) -> Int {
        let start = starts[line]
        var end = line + 1 < count ? starts[line + 1] : units.count
        while end > start, Self.isBreak(units[end - 1]) { end -= 1 }
        return end
    }

    func content(_ line: Int) -> ArraySlice<unichar> { units[starts[line]..<contentEnd(line)] }

    func string(_ range: Range<Int>) -> String { String(decoding: units[range], as: UTF16.self) }

    /// The characters that go in and out with `lines`. At the end of the text
    /// that is the break before them, as there is none after the last line.
    func span(_ lines: Range<Int>) -> Range<Int> {
        guard lines.upperBound >= count else { return starts[lines.lowerBound]..<starts[lines.upperBound] }
        return (lines.lowerBound == 0 ? 0 : contentEnd(lines.lowerBound - 1))..<units.count
    }

    /// The columns a line is indented by; nil for a blank one.
    fileprivate func indent(_ line: Int) -> Int? {
        var columns = 0
        for unit in content(line) {
            switch unit {
            case 0x20: columns += 1
            case 0x09: columns += 4
            default: return columns
            }
        }
        return nil
    }
}

/// Neighbouring lines that differ from the committed text. Lines count from 0.
struct LineChange: Equatable, Sendable {
    enum Kind { case added, edited, deleted }

    /// Where it is in the editor; empty for deleted lines, which were before `lowerBound`.
    var lines: Range<Int>
    /// The committed lines in their place; empty for added ones.
    var committed: Range<Int>

    var kind: Kind {
        if committed.isEmpty { return .added }
        return lines.isEmpty ? .deleted : .edited
    }
}

/// A file as the last commit has it.
struct CommittedText: Sendable {
    let text: String
    let lines: TextLines
    /// One number per distinct line, so that comparing lines is comparing numbers.
    private let numbers: [ArraySlice<unichar>: Int32]
    private let sequence: [Int32]

    init(_ text: String) {
        self.text = text
        let lines = TextLines(text)
        var numbers: [ArraySlice<unichar>: Int32] = [:]
        var sequence: [Int32] = []
        sequence.reserveCapacity(lines.count)
        for line in 0..<lines.count {
            let next = Int32(numbers.count)
            let content = lines.content(line)
            if let known = numbers[content] {
                sequence.append(known)
            } else {
                numbers[content] = next
                sequence.append(next)
            }
        }
        self.lines = lines
        self.numbers = numbers
        self.sequence = sequence
    }

    /// What `text` changed, from top to bottom, with an unchanged line between any two.
    func changes(in text: TextLines) -> [LineChange] {
        // -1: a line the commit does not have, which matches none of its own.
        let new = (0..<text.count).map { numbers[text.content($0)] ?? -1 }
        var diff = LineDiff(old: sequence, new: new)
        diff.run()
        return diff.changes(old: lines, new: text)
    }
}

/// Myers' shortest edit script, with a limit on the work: beyond it the lines
/// found once in both texts divide the rest into smaller problems.
private struct LineDiff {
    let old: [Int32]
    let new: [Int32]
    private var oldKept: [Bool]
    private var newKept: [Bool]

    private static let maxEdits = 800

    init(old: [Int32], new: [Int32]) {
        self.old = old
        self.new = new
        oldKept = Array(repeating: false, count: old.count)
        newKept = Array(repeating: false, count: new.count)
    }

    mutating func run() { compare(0..<old.count, 0..<new.count) }

    private mutating func keep(_ i: Int, _ j: Int) {
        oldKept[i] = true
        newKept[j] = true
    }

    private mutating func compare(_ a: Range<Int>, _ b: Range<Int>) {
        var (i, j, iEnd, jEnd) = (a.lowerBound, b.lowerBound, a.upperBound, b.upperBound)
        while i < iEnd, j < jEnd, old[i] == new[j] {
            keep(i, j)
            i += 1
            j += 1
        }
        while i < iEnd, j < jEnd, old[iEnd - 1] == new[jEnd - 1] {
            iEnd -= 1
            jEnd -= 1
            keep(iEnd, jEnd)
        }
        guard i < iEnd, j < jEnd, !shortestEdit(i..<iEnd, j..<jEnd) else { return }
        // Without lines to hold on to, all of it changed.
        let anchors = anchors(i..<iEnd, j..<jEnd)
        guard !anchors.isEmpty else { return }
        for (x, y) in anchors {
            keep(x, y)
            compare(i..<x, j..<y)
            (i, j) = (x + 1, y + 1)
        }
        compare(i..<iEnd, j..<jEnd)
    }

    /// Marks what stays; false, with nothing marked, when that takes too many edits.
    private mutating func shortestEdit(_ a: Range<Int>, _ b: Range<Int>) -> Bool {
        let (n, m) = (a.count, b.count)
        let limit = min(n + m, Self.maxEdits)
        // `furthest[k + offset]`: how far down `a` the best path on diagonal k got.
        let offset = limit + 1
        var furthest = [Int32](repeating: 0, count: 2 * offset + 1)
        // The state each round started from, diagonals -(d - 1)...(d - 1).
        var rounds: [[Int32]] = []
        for d in 0...limit {
            rounds.append(d == 0 ? [] : Array(furthest[(offset - d + 1)...(offset + d - 1)]))
            for k in stride(from: -d, through: d, by: 2) {
                let down = k == -d || (k != d && furthest[offset + k - 1] < furthest[offset + k + 1])
                var x = down ? Int(furthest[offset + k + 1]) : Int(furthest[offset + k - 1]) + 1
                var y = x - k
                while x < n, y < m, old[a.lowerBound + x] == new[b.lowerBound + y] {
                    x += 1
                    y += 1
                }
                furthest[offset + k] = Int32(x)
                guard x >= n, y >= m else { continue }
                walkBack(rounds, a, b)
                return true
            }
        }
        return false
    }

    private mutating func walkBack(_ rounds: [[Int32]], _ a: Range<Int>, _ b: Range<Int>) {
        var (x, y) = (a.count, b.count)
        for d in stride(from: rounds.count - 1, to: 0, by: -1) {
            let before = rounds[d], middle = d - 1
            let k = x - y
            let down = k == -d || (k != d && before[middle + k - 1] < before[middle + k + 1])
            let previousK = down ? k + 1 : k - 1
            let previousX = Int(before[middle + previousK]), previousY = previousX - previousK
            while x > previousX, y > previousY {
                x -= 1
                y -= 1
                keep(a.lowerBound + x, b.lowerBound + y)
            }
            (x, y) = (previousX, previousY)
        }
        while x > 0, y > 0 {
            x -= 1
            y -= 1
            keep(a.lowerBound + x, b.lowerBound + y)
        }
    }

    /// The lines that are there once in either text, as many as come in the same order.
    private func anchors(_ a: Range<Int>, _ b: Range<Int>) -> [(Int, Int)] {
        func once(_ sequence: [Int32], _ range: Range<Int>) -> [Int32: Int] {
            var places: [Int32: Int] = [:]
            for index in range { places[sequence[index]] = places[sequence[index]] == nil ? index : -1 }
            return places
        }
        let inNew = once(new, b)
        let pairs = once(old, a).compactMap { line, i in inNew[line].flatMap { i >= 0 && $0 >= 0 ? (i, $0) : nil } }.sorted { $0.0 < $1.0 }
        // Longest increasing run of the places in `new`: `tails[n]` ends the best one of length n + 1.
        var tails: [Int] = []
        var previous = Array(repeating: -1, count: pairs.count)
        for (index, pair) in pairs.enumerated() {
            var low = 0, high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if pairs[tails[middle]].1 < pair.1 { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var result: [(Int, Int)] = []
        var index = tails.last ?? -1
        while index >= 0 {
            result.append(pairs[index])
            index = previous[index]
        }
        return result.reversed()
    }

    // MARK: Changes

    func changes(old oldText: TextLines, new newText: TextLines) -> [LineChange] {
        var changes: [LineChange] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            if i < old.count, j < new.count, oldKept[i], newKept[j] {
                i += 1
                j += 1
                continue
            }
            let (iStart, jStart) = (i, j)
            while i < old.count, !oldKept[i] { i += 1 }
            while j < new.count, !newKept[j] { j += 1 }
            changes.append(LineChange(lines: jStart..<j, committed: iStart..<i))
        }
        for index in changes.indices {
            let before = index > 0 ? changes[index - 1] : nil
            let after = index + 1 < changes.count ? changes[index + 1] : nil
            let change = changes[index]
            switch change.kind {
            case .edited:
                break
            case .added:
                let shift = Self.slide(change.lines, in: new, text: newText, from: before.map { $0.lines.upperBound + 1 } ?? 0, to: after.map { $0.lines.lowerBound - 1 } ?? new.count)
                changes[index] = change.shifted(by: shift)
            case .deleted:
                let shift = Self.slide(change.committed, in: old, text: oldText, from: before.map { $0.committed.upperBound + 1 } ?? 0, to: after.map { $0.committed.lowerBound - 1 } ?? old.count)
                changes[index] = change.shifted(by: shift)
            }
        }
        return changes
    }

    /// A new function between two others can be told as "its lines and the
    /// blank one after" or as "the end of the one before, …": the same edit.
    /// How far to move the block so that it starts at its outermost line.
    private static func slide(_ block: Range<Int>, in sequence: [Int32], text: TextLines, from low: Int, to high: Int) -> Int {
        let reach = 400
        var top = block.lowerBound
        while top > low, block.lowerBound - top < reach, sequence[top - 1] == sequence[top + block.count - 1] { top -= 1 }
        var best = block.lowerBound, bestIndent = Int.max
        var start = top
        while true {
            let indent = text.indent(start) ?? Int.max - 1
            if indent <= bestIndent { (best, bestIndent) = (start, indent) }
            guard start + block.count < high, start - top < 2 * reach, sequence[start] == sequence[start + block.count] else { break }
            start += 1
        }
        return best - block.lowerBound
    }
}

private extension LineChange {
    func shifted(by shift: Int) -> LineChange {
        LineChange(lines: (lines.lowerBound + shift)..<(lines.upperBound + shift), committed: (committed.lowerBound + shift)..<(committed.upperBound + shift))
    }
}
