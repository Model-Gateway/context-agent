import Foundation

/// The one line a stretch of work comes down to: "Thought for 4s, read 5
/// files", "Ran python3 -m unittest, 14 passed". Every word comes from the
/// steps themselves; what is not known is left out.
struct ActivitySummary: Equatable {
    struct Part: Equatable {
        var text: String
        /// Something went wrong here (drawn in `danger`).
        var isProblem = false
    }

    private(set) var parts: [Part] = []

    var text: String { parts.map(\.text).joined(separator: ", ") }

    init(_ steps: [ActivityStep]) {
        var hasThought = false
        var thought: TimeInterval?
        var calls: [ToolCallItem] = []
        var stopped = false
        var denied: Set<String> = []
        var notes = 0
        for step in steps {
            switch step {
            case .thinking(let turn):
                hasThought = true
                if let duration = turn.thinkingDuration { thought = (thought ?? 0) + duration }
            case .tools(let group):
                calls.append(contentsOf: group.calls)
                if group.terminal == .stopped { stopped = true }
            case .approval(let item):
                if item.decision == .deny { denied.insert(item.id) }
            case .notes(let notice):
                notes += notice.detailLines.count
            }
        }

        if hasThought {
            parts.append(Part(text: Self.thinking(thought).lowercased()))
        }

        // Calls of one kind count together, in the order the kinds came up.
        var order: [Kind] = []
        var byKind: [Kind: [ToolCallItem]] = [:]
        for call in calls {
            let kind = Kind(call)
            if byKind[kind] == nil { order.append(kind) }
            byKind[kind, default: []].append(call)
        }
        // Refused and stopped calls are told apart from failed ones, and a
        // failure is told once.
        let refused = Set(calls.filter { call in call.approvalRequestId.map(denied.contains) ?? false }.map(\.id))
        let halted = Set(stopped ? calls.filter { $0.status == .failed && $0.summary == "stopped" }.map(\.id) : [])
        var failed = Set(calls.filter { $0.status == .failed }.map(\.id)).subtracting(refused).subtracting(halted)
        for kind in order {
            let group = byKind[kind] ?? []
            if kind != .ran, group.allSatisfy({ failed.contains($0.id) }) {
                parts.append(Part(text: "could not " + Self.infinitive(kind.phrase(group, alone: calls.count == 1)), isProblem: true))
                failed.subtract(group.map(\.id))
                continue
            }
            parts.append(Part(text: kind.phrase(group, alone: calls.count == 1)))
            guard kind == .ran else { continue }
            if let result = group.last(where: { CommandResult.of($0).hasTests }).map(CommandResult.of) {
                if result.passed > 0 || result.failed == 0 { parts.append(Part(text: "\(result.passed) passed")) }
                if result.failed > 0 {
                    parts.append(Part(text: "\(result.failed) failed", isProblem: true))
                    failed.subtract(group.filter { CommandResult.of($0).failed > 0 }.map(\.id))
                }
            } else if group.count == 1, let exit = CommandResult.of(group[0]).exit {
                parts.append(Part(text: exit, isProblem: failed.contains(group[0].id)))
                failed.remove(group[0].id)
            }
        }
        if !failed.isEmpty { parts.append(Part(text: calls.count == 1 ? "failed" : "\(failed.count) call\(failed.count == 1 ? "" : "s") failed", isProblem: true)) }
        if !refused.isEmpty { parts.append(Part(text: calls.count == 1 ? "denied" : "\(refused.count) denied")) }
        if !halted.isEmpty { parts.append(Part(text: "stopped")) }

        if parts.isEmpty {
            if case .approval(let item)? = steps.first(where: { if case .approval = $0 { return true } else { return false } }) {
                parts = [Part(text: ApprovalCardView.resolvedText(item))]
            } else if notes > 0 {
                parts = [Part(text: "\(notes) run note\(notes == 1 ? "" : "s")")]
            }
        }
        if !parts.isEmpty { parts[0].text = parts[0].text.prefix(1).uppercased() + parts[0].text.dropFirst() }
    }

    /// "Thought for 4s"; the history keeps no thinking times, and no one
    /// counts half a second.
    static func thinking(_ duration: TimeInterval?) -> String {
        guard let duration else { return "Thought" }
        return duration >= 1 ? "Thought for \(TranscriptFormat.duration(duration))" : "Thought briefly"
    }

    /// "edited app.py" → "edit app.py"
    private static func infinitive(_ phrase: String) -> String {
        let verbs = ["edited": "edit", "created": "create", "searched": "search", "listed": "list", "ran": "run", "checked": "check", "looked": "look", "used": "use", "worked": "work", "started": "start", "asked": "ask"]
        let words = phrase.split(separator: " ", maxSplits: 1).map(String.init)
        guard let verb = words.first.flatMap({ verbs[$0] }) else { return phrase }
        return ([verb] + words.dropFirst()).joined(separator: " ")
    }

    /// What a call did, as far as the line tells calls apart.
    private enum Kind: Hashable {
        case read, searched, listed, edited, ran, checked, git, remembered, context, web, page, browser, agents, asked
        case server(String), other(String)

        init(_ call: ToolCallItem) {
            switch call.name {
            case "read_file": self = .read
            case "search_code", "find_symbol", "find_references": self = .searched
            case "list_files": self = .listed
            case "apply_patch", "write_file": self = .edited
            case "execute_command": self = .ran
            // Without a command it is the project's own checks.
            case "run_validation": self = call.arguments["command"]?.stringValue == nil ? .checked : .ran
            case "git_status", "git_diff": self = .git
            case "retrieve_memory": self = .remembered
            case "inspect_context": self = .context
            case "web_search": self = .web
            case "web_fetch": self = .page
            case "browser": self = .browser
            case "spawn_agents", "send_input", "wait_agents", "read_agent", "close_agent": self = .agents
            case "ask_user": self = .asked
            default:
                self = ToolMetadata.mcpParts(call.name).map { .server($0.server) } ?? .other(ToolMetadata.info(for: call.name).label.lowercased())
            }
        }

        /// `alone`: the only call of the line, which has room for the whole path.
        func phrase(_ calls: [ToolCallItem], alone: Bool) -> String {
            switch self {
            case .read:
                return "read " + Self.files(calls, alone: alone)
            case .edited:
                let created = calls.allSatisfy { $0.summary.hasPrefix("created") }
                return (created ? "created " : "edited ") + Self.files(calls, alone: alone)
            case .searched:
                if calls.count == 1, let target = calls[0].target { return "searched for “\(ToolMetadata.abbreviate(target, limit: 40))”" }
                return calls.count == 1 ? "searched the code" : "searched \(calls.count) times"
            case .listed:
                return "listed files"
            case .ran:
                if calls.count == 1, let command = calls[0].target { return "ran \(ToolMetadata.abbreviate(command, limit: 60))" }
                return "ran \(calls.count) command\(calls.count == 1 ? "" : "s")"
            case .checked: return "ran the checks"
            case .git: return "checked Git"
            case .remembered: return "looked in memory"
            case .context: return "checked the context"
            case .web: return calls.count == 1 ? "searched the web" : "searched the web \(calls.count) times"
            case .page:
                if calls.count == 1, let host = calls[0].arguments["url"]?.stringValue.flatMap({ URL(string: $0)?.host() }) { return "read \(host)" }
                return "read \(calls.count) page\(calls.count == 1 ? "" : "s")"
            case .browser: return "used the browser"
            case .agents:
                let started = calls.filter { $0.name == "spawn_agents" }.reduce(0) { $0 + ($1.arguments["agents"]?.arrayValue?.count ?? 0) }
                return started > 0 ? "started \(started) agent\(started == 1 ? "" : "s")" : "worked with agents"
            case .asked: return "asked you"
            case .server(let name): return "used \(name)"
            case .other(let label): return "used \(label)"
            }
        }

        /// "app.py", or "5 files" (a file read twice counts once).
        private static func files(_ calls: [ToolCallItem], alone: Bool) -> String {
            let paths = Set(calls.compactMap(ToolMetadata.pathArgument))
            guard paths.count == 1, let path = paths.first else { return "\(max(paths.count, 1)) file\(paths.count > 1 ? "s" : "")" }
            return alone ? path : (path as NSString).lastPathComponent
        }
    }
}

/// How a command ended: the tests its output counts, and a non-zero exit.
struct CommandResult: Equatable {
    var passed = 0
    var failed = 0
    var hasTests = false
    /// "exit 1", "timed out"; nil after a clean exit.
    var exit: String?

    private struct Key: Hashable {
        var id: String
        var length: Int
        var summary: String
    }

    /// Reading a long test log takes a while and never changes its answer.
    private static let cache = RenderCache<Key, CommandResult>(countLimit: 512)

    static func of(_ call: ToolCallItem) -> CommandResult {
        cache.value(for: Key(id: call.id, length: call.output?.content.utf8.count ?? 0, summary: call.summary)) {
            var result = parse(call.output?.content ?? "")
            // "cargo test → exit 101"
            if let arrow = call.summary.range(of: "→ ", options: .backwards) {
                let status = call.summary[arrow.upperBound...]
                if status.hasPrefix("TIMED OUT") {
                    result.exit = "timed out"
                } else if status.hasPrefix("exit "), status != "exit 0" {
                    result.exit = String(status)
                }
            }
            return result
        }
    }

    /// The totals that cargo, pytest, unittest, Jest, Vitest and Swift print.
    static func parse(_ output: String) -> CommandResult {
        var result = CommandResult()
        guard !output.isEmpty else { return result }
        for line in output.suffix(65_536).split(whereSeparator: \.isNewline) {
            let line = String(line)
            if line.contains("test result: ") {
                // One line per crate and per test binary.
                result.passed += number(before: " passed", in: line) ?? 0
                result.failed += number(before: " failed", in: line) ?? 0
                result.hasTests = true
            } else if line.hasPrefix("Ran "), line.contains(" test"), let total = number(before: " test", in: line) {
                result.passed = total
                result.failed = 0
                result.hasTests = true
            } else if line.hasPrefix("FAILED ("), result.hasTests {
                result.failed = (number(after: "failures=", in: line) ?? 0) + (number(after: "errors=", in: line) ?? 0)
                result.passed = max(0, result.passed - result.failed)
            } else if line.hasPrefix("="), line.contains(" in "), line.contains(" passed") || line.contains(" failed") {
                result.passed = number(before: " passed", in: line) ?? 0
                result.failed = number(before: " failed", in: line) ?? 0
                result.hasTests = true
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("Tests"), line.contains(" passed") || line.contains(" failed") {
                result.passed = number(before: " passed", in: line) ?? 0
                result.failed = number(before: " failed", in: line) ?? 0
                result.hasTests = true
            } else if line.contains("Executed "), line.contains(" tests, with "), let total = number(before: " tests, with ", in: line) {
                result.failed = number(before: " failure", in: line) ?? 0
                result.passed = max(0, total - result.failed)
                result.hasTests = true
            }
        }
        return result
    }

    private static func number(before word: String, in line: String) -> Int? {
        guard let range = line.range(of: word) else { return nil }
        return Int(String(line[..<range.lowerBound].reversed().prefix(while: \.isNumber).reversed()))
    }

    private static func number(after word: String, in line: String) -> Int? {
        guard let range = line.range(of: word) else { return nil }
        return Int(line[range.upperBound...].prefix(while: \.isNumber))
    }
}
