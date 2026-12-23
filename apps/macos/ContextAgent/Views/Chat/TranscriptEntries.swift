import Foundation

// The transcript as it is drawn: what the reducer committed step by step
// (reasoning, tool groups, answered approvals, run notes) reads as one quiet
// line per stretch of work (`ActivityView`), so several `TranscriptItem`s can
// share one row. Messages, cards and notices stay rows of their own.

/// One stretch of work between two messages, step by step.
enum ActivityStep: Identifiable, Equatable {
    case thinking(AssistantTurn)
    case tools(ToolGroup)
    case approval(ApprovalItem)
    case notes(NoticeItem)

    var id: String {
        switch self {
        case .thinking(let turn): return turn.id
        case .tools(let group): return group.id
        case .approval(let item): return item.id
        case .notes(let notice): return notice.id
        }
    }

    init?(_ item: TranscriptItem) {
        switch item {
        case .assistant(let turn): self = .thinking(turn)
        case .tools(let group): self = .tools(group)
        case .approval(let approval): self = .approval(approval)
        case .notice(let notice): self = .notes(notice)
        case .user, .agents, .outcome: return nil
        }
    }

    static func activityId(_ stepId: String) -> String { "activity-" + stepId }

    var isNotes: Bool {
        if case .notes = self { return true }
        return false
    }
}

/// One row of the transcript: the committed items it stands for, by index.
struct TranscriptEntry: Identifiable, Equatable {
    var id: String
    var indices: [Int]
    /// The items are the steps of one activity line; otherwise the row is
    /// one item (a reply's reasoning belongs to the line above it).
    var isActivity: Bool
}

/// The rows of a transcript. Built from the items' kinds alone, once per
/// committed change: nothing here reads what a run is streaming.
struct TranscriptLayout {
    private(set) var entries: [TranscriptEntry] = []
    /// While a run is going, the steps of its latest activity: `LiveTurnView`
    /// draws them in one line with what is still streaming.
    private(set) var tail: [Int] = []

    init(items: [TranscriptItem], isRunning: Bool) {
        entries.reserveCapacity(items.count)
        var open: [Int] = []
        // Run notes alone make no line: they wait for the work they belong to.
        var hasWork = false

        func close(notesToo: Bool = false) {
            guard hasWork || (notesToo && !open.isEmpty) else { return }
            entries.append(TranscriptEntry(id: Self.activityId(open, items), indices: open, isActivity: true))
            open = []
            hasWork = false
        }

        for index in items.indices {
            switch items[index] {
            case .assistant(let turn):
                if !turn.reasoning.isEmpty {
                    open.append(index)
                    hasWork = true
                }
                guard !turn.text.isEmpty else { continue }
                close()
            case .tools:
                open.append(index)
                hasWork = true
                continue
            case .approval(let approval):
                if !approval.isPending {
                    open.append(index)
                    hasWork = true
                    continue
                }
                close()
            case .notice(let notice):
                if Self.isNotes(items[index]), !notice.isEmpty {
                    open.append(index)
                    continue
                }
                close()
            case .agents:
                close()
            case .user, .outcome:
                close(notesToo: true)
            }
            entries.append(TranscriptEntry(id: items[index].id, indices: [index], isActivity: false))
        }
        if isRunning {
            tail = open
        } else {
            close(notesToo: true)
        }
    }

    /// The row that shows the item at `index`: a reply rather than its reasoning.
    func entryIndex(ofItem index: Int) -> Int? {
        entries.lastIndex { $0.indices.contains(index) }
    }

    /// Named after the first step of work, which keeps its id from the
    /// moment it starts streaming: what the user opened stays open.
    private static func activityId(_ steps: [Int], _ items: [TranscriptItem]) -> String {
        let first = steps.first { !isNotes(items[$0]) } ?? steps[0]
        return ActivityStep.activityId(items[first].id)
    }

    /// Checkpoints and task-boundary notes, nothing the user has to read.
    private static func isNotes(_ item: TranscriptItem) -> Bool {
        if case .notice(let notice) = item { return !notice.isError && notice.lines.isEmpty }
        return false
    }
}

/// What the row of a finished run needs from the rest of its turn.
struct RunContext: Equatable {
    /// The message that started the run.
    var prompt: UserTurn?
    /// The run's last reply.
    var reply: AssistantTurn?
    /// Lines added and removed per file by the run's edits; a file is
    /// missing when that is not known (a command changed it, or it was
    /// overwritten).
    var changes: [String: LineChanges] = [:]
    /// Nothing was said after this run.
    var isLast = false

    struct LineChanges: Equatable {
        var added = 0
        var removed = 0
    }

    /// Reads back from the outcome at `index` to the message that started it.
    @MainActor
    init(items: [TranscriptItem], outcomeAt index: Int, root: String, memory: ActivityMemory?) {
        isLast = !items[(index + 1)...].contains { if case .user = $0 { return true } else { return false } }
        guard case .outcome(let outcome) = items[index] else { return }
        var calls: [ToolCallItem] = []
        search: for item in items[..<index].reversed() {
            switch item {
            case .user(let turn):
                if turn.isRuntime || turn.isSteering { continue }
                prompt = turn
                break search
            case .outcome:
                break search
            case .assistant(let turn):
                if reply == nil, !turn.text.isEmpty { reply = turn }
            case .tools(let group):
                calls.append(contentsOf: group.calls)
            case .agents(let group):
                for agent in group.agents { calls.append(contentsOf: agent.calls) }
            case .approval, .notice:
                continue
            }
        }
        guard !outcome.outcome.modifiedFiles.isEmpty else { return }
        // Nothing a finished run edited changes any more: counted once.
        if let known = memory?.changes[outcome.id] {
            changes = known
        } else {
            changes = Self.changes(calls, files: Set(outcome.outcome.modifiedFiles), root: root)
            memory?.changes[outcome.id] = changes
        }
    }

    private static func changes(_ calls: [ToolCallItem], files: Set<String>, root: String) -> [String: LineChanges] {
        var found: [String: LineChanges] = [:]
        var unknown: Set<String> = []
        for call in calls where call.status == .succeeded && (call.name == "write_file" || call.name == "apply_patch") {
            guard var path = ToolMetadata.pathArgument(for: call) else { continue }
            path = AppState.relativePath(path, root: root)
            if path.hasPrefix("./") { path.removeFirst(2) }
            guard files.contains(path) else { continue }
            // An overwrite's old lines are not in the call.
            guard let lines = ToolMetadata.lineChanges(for: call), !call.summary.hasPrefix("replaced") else {
                unknown.insert(path)
                continue
            }
            found[path, default: LineChanges()].added += lines.added
            found[path, default: LineChanges()].removed += lines.removed
        }
        return found.filter { !unknown.contains($0.key) }
    }
}
