import SwiftUI

/// Sample chats for the previews and for the self-test's pictures of what a
/// mock run does not produce (an approval, questions, sub-agents, failures,
/// a long message).
@MainActor
enum ChatPreviewData {
    enum Sample: CaseIterable {
        /// A finished run with changed files, then a new one at work.
        case answer
        /// A long message, a failed run and a run that left things open.
        case troubles
        /// Commands waiting for approval.
        case approval
        /// Sub-agents at work and questions for the user.
        case agents
        /// A long answer with headings, lists and much **bold**.
        case formatted
    }

    static func fill(_ chat: ChatState, with sample: Sample) {
        chat.transcript.removeAll()
        chat.live = nil
        chat.liveTools = nil
        chat.liveAgents = nil
        chat.pendingApproval = nil
        chat.pendingQuestion = nil
        chat.lastError = nil
        switch sample {
        case .answer: answer(chat)
        case .troubles: troubles(chat)
        case .approval: approval(chat)
        case .agents: agents(chat)
        case .formatted: formatted(chat)
        }
    }

    // MARK: Pieces

    private static func call(_ name: String, _ arguments: [String: JSONValue], _ summary: String = "", status: ToolCallStatus = .succeeded, output: String? = nil, ms: Int = 12) -> ToolCallItem {
        var call = ToolCallItem(callId: UUID().uuidString, name: name, arguments: .object(arguments), status: status, summary: summary, durationMs: status == .running ? nil : ms)
        call.output = output.map { ToolOutput(content: $0, fullLength: $0.utf8.count, isError: status == .failed, tool: name) }
        return call
    }

    private static func read(_ path: String) -> ToolCallItem {
        call("read_file", ["path": .string(path)], "read \(path) lines 1-80 of 80", output: "import json\nfrom http.server import BaseHTTPRequestHandler")
    }

    private static func patch(_ path: String, added: Int, removed: Int, status: ToolCallStatus = .succeeded) -> ToolCallItem {
        let old = (0..<removed).map { "old line \($0)" }.joined(separator: "\n")
        let new = (0..<added).map { "new line \($0)" }.joined(separator: "\n")
        return call("apply_patch", ["path": .string(path), "edits": .array([.object(["old_text": .string(old), "new_text": .string(new)])])], status == .failed ? "old_text was not found in \(path)" : "patched \(path) (1 edit(s))", status: status)
    }

    private static func group(_ calls: [ToolCallItem], terminal: ToolGroupTerminal? = .done) -> TranscriptItem {
        .tools(ToolGroup(calls: calls, terminal: terminal))
    }

    private static func thought(_ seconds: TimeInterval, _ text: String) -> TranscriptItem {
        .assistant(AssistantTurn(reasoning: text, isStreaming: false, thinkingDuration: seconds))
    }

    private static func reply(_ text: String) -> TranscriptItem {
        .assistant(AssistantTurn(text: text, isStreaming: false, taskId: "t1"))
    }

    private static func outcome(_ status: TaskStatus, _ summary: String = "", files: [String] = [], checks: [ValidationRecord] = [], open: [String] = [], repeats: Bool = true, ms: Int = 42_000) -> TranscriptItem {
        let usage = TokenUsage(promptTokens: 18_200, completionTokens: 1_400, cachedPromptTokens: nil, reasoningTokens: nil, source: .reported)
        return .outcome(OutcomeItem(outcome: TaskOutcome(taskId: "t1", status: status, summary: summary, modifiedFiles: files, validation: checks, unresolved: open, steps: 6, modelCalls: 5, toolCalls: 9, usage: usage, costUsd: 0.12, durationMs: ms), summaryRepeatsReply: repeats))
    }

    // MARK: Samples

    private static func answer(_ chat: ChatState) {
        let tests = "..............\n----------------------------------------------------------------------\nRan 14 tests in 0.021s\n\nOK"
        chat.transcript.append(.user(UserTurn(text: "Add rate limiting to the API, 60 requests a minute per client. Keep it in the standard library.\n\nAttached files:\n- services/api/app.py", messageId: 1, hasSnapshot: true)))
        chat.transcript.append(thought(4.2, "The server has no middleware.\n\nA limiter can sit at the top of do_GET."))
        chat.transcript.append(group(["services/api/app.py", "services/api/test_app.py", "services/api/store.py", "README.md", "Makefile"].map(read)))
        chat.transcript.append(reply("The API has no middleware, so I added a small sliding-window limiter and call it at the top of `do_GET`. Each client address gets 60 requests a minute. After that the server answers 429."))
        chat.transcript.append(group([patch("services/api/app.py", added: 38, removed: 4), patch("services/api/test_app.py", added: 22, removed: 0), patch("README.md", added: 4, removed: 1)]))
        chat.transcript.append(group([call("execute_command", ["command": .string("python3 -m unittest")], "python3 -m unittest → exit 0", output: tests, ms: 2_100)]))
        chat.transcript.append(reply("All 14 tests pass, including two new ones for the limit. Limits live in memory, so they reset when the server restarts."))
        chat.transcript.append(outcome(.completed, files: ["services/api/app.py", "services/api/test_app.py", "README.md"]))
        chat.transcript.append(.user(UserTurn(text: "Return a Retry-After header too")))
        chat.status = .running(RunProgress(state: .investigating, step: 1, startedAt: Date()))
        chat.liveTools = ToolGroup(calls: [call("apply_patch", ["path": .string("services/api/app.py")], status: .running)])
    }

    private static func formatted(_ chat: ChatState) {
        chat.transcript.append(.user(UserTurn(text: "Why can't I call the models?", messageId: 1)))
        chat.transcript.append(group([call("execute_command", ["command": .string("python3 check_models.py")], "python3 check_models.py → exit 1", status: .failed, output: "Operation not allowed")]))
        let answer = """
        The models are **listed as available** in the account, but **invocation is blocked** with "Operation not allowed". This means:

        ### The Problem

        Your account can **see** the models in the catalogue (via `list_models`), but **cannot invoke** them. This is a **model access issue**.

        There is a two-step process:

        1. **Model visibility** — you have this (you can see 100 models)
        2. **Model access** — you don't have this (can't actually use them)

        ### Why This Happens

        The service requires you to **explicitly request access** to each model family in the console before you can invoke them. This is separate from permissions: even with full admin rights, you can't invoke a model until you've clicked "Enable".

        ## The **Fix**

        You (or whoever owns the account) need to:

        1. Go to **Console → Model access**
        2. Click **"Manage model access"** or **"Enable specific models"**
        3. Check the boxes for the models you want
           - some have a **use-case form**
        4. Click **"Save changes"**

        #### Afterwards

        For **most models**, access is usually **granted instantly**. For **the others** there may be a form to fill out, but approval is typically automatic.
        """
        chat.transcript.append(reply(answer))
        chat.transcript.append(outcome(.completed))
        chat.transcript.append(.user(UserTurn(text: "And then?")))
        chat.transcript.append(reply(answer))
        chat.transcript.append(outcome(.completed))
        chat.status = .finished(.completed)
    }

    private static func troubles(_ chat: ChatState) {
        let log = (1...40).map { "2026-10-21 10:00:\($0) GET /products/\($0) 200" }.joined(separator: "\n")
        chat.transcript.append(.user(UserTurn(text: "The server drops connections under load. This is the log:\n\n" + log, messageId: 1)))
        chat.transcript.append(.notice(NoticeItem(detailLines: ["checkpoint: before the run"])))
        chat.transcript.append(group([read("services/api/app.py"), patch("services/api/app.py", added: 3, removed: 1, status: .failed), call("execute_command", ["command": .string("python3 -m unittest")], "python3 -m unittest → exit 1", status: .failed, output: "Ran 14 tests in 0.021s\n\nFAILED (failures=2)")]))
        chat.transcript.append(reply("""
        ## What happens

        The server handles **one request at a time**, so a slow client holds up everyone else:

        1. `do_GET` reads the whole catalogue
        2. the socket stays open until the client is done
           - that is up to 30 seconds

        | Clients | Before | After |
        |---|---|---|
        | 1 | 12 ms | 12 ms |
        | 50 | 640 ms | 31 ms |

        ```python
        server = ThreadingHTTPServer(("", 8080), Handler)
        server.serve_forever()
        ```

        > Limits live in memory.

        See `services/api/app.py` for the rest.
        """))
        chat.transcript.append(outcome(.blocked, "Two tests still fail.", files: ["services/api/app.py"], checks: [ValidationRecord(command: "python3 -m unittest", passed: false, exitCode: 1, durationMs: 2_100, summary: "2 of 14 failed"), ValidationRecord(command: "ruff check", passed: true, exitCode: 0, durationMs: 300, summary: "")], open: ["test_limit_resets still fails", "The README does not mention the new flag"], repeats: false))
        chat.transcript.append(.user(UserTurn(text: "Try again")))
        chat.transcript.append(.notice(NoticeItem(lines: ["The provider did not answer in time."], isError: true)))
        chat.lastError = "The provider did not answer in time."
        chat.status = .finished(.failed)
    }

    private static func approval(_ chat: ChatState) {
        let done = ApprovalRequest(id: "approval_call_1", tool: "execute_command", risk: .execute, summary: "run: python3 -m unittest", details: "python3 -m unittest", reason: "")
        let request = ApprovalRequest(id: "approval_call_2", tool: "execute_command", risk: .destructive, summary: "run: git push --force-with-lease", details: "git push --force-with-lease origin main", reason: "Destructive commands always need approval.")
        chat.transcript.append(.user(UserTurn(text: "Run the tests, then push")))
        chat.transcript.append(group([call("execute_command", ["command": .string("python3 -m unittest")], "python3 -m unittest → exit 0", output: "Ran 14 tests in 0.021s\n\nOK")]))
        chat.transcript.append(.approval(ApprovalItem(request: done, decision: .approve)))
        var push = call("execute_command", ["command": .string("git push --force-with-lease origin main")], status: .running)
        push.approvalRequestId = request.id
        chat.transcript.append(reply("The tests pass, so I am pushing."))
        chat.transcript.append(group([push], terminal: nil))
        chat.transcript.append(.approval(ApprovalItem(request: request)))
        chat.pendingApproval = request
        chat.status = .running(RunProgress(state: .investigating, step: 3, startedAt: Date()))
    }

    private static func agents(_ chat: ChatState) {
        var explorer = AgentRun(id: "agent-1", agentTaskId: "a1", name: "auth-explorer", mode: .explore, objective: "Find where sessions are created.")
        explorer.startedAt = Date().addingTimeInterval(-24)
        explorer.calls = [read("src/auth.rs"), call("search_code", ["query": .string("fn login")], status: .running)]
        var fixer = AgentRun(id: "agent-2", agentTaskId: "a2", name: "api-implementer", mode: .implement, objective: "Add the /sessions endpoint.")
        fixer.startedAt = Date().addingTimeInterval(-62)
        fixer.endedAt = Date()
        fixer.status = .finished(.completed)
        fixer.calls = [patch("src/api.rs", added: 12, removed: 0)]
        chat.transcript.append(.user(UserTurn(text: "Add a sessions endpoint. Use agents.")))
        chat.transcript.append(group([call("spawn_agents", ["agents": .array([.object(["name": .string("auth-explorer")]), .object(["name": .string("api-implementer")])])], "started 2 agents")]))
        chat.liveAgents = AgentGroup(agents: [explorer, fixer], startedAt: Date().addingTimeInterval(-62))
        chat.pendingQuestion = QuestionRequest(projectId: chat.projectId, sessionId: chat.sessionId, requestId: "question_0", questions: [
            AgentQuestion(question: "Where should the sessions live?", header: "Storage", options: [
                .init(label: "In memory (Recommended)", description: "Fastest; lost on restart"),
                .init(label: "SQLite", description: "Survives restarts; one more table"),
            ]),
        ])
        chat.status = .running(RunProgress(state: .investigating, step: 3, startedAt: Date()))
    }

    // MARK: Previews

    static func make(_ sample: Sample) -> (AppState, ChatState) {
        let appState = AppState()
        let summary = SessionSummary(id: "s1", model: "gpt-4.1", mode: "desktop", title: "Add rate limiting to the API", createdAt: "2026-10-20T09:00:00Z", updatedAt: "2026-10-21T10:00:00Z", activeTaskId: nil, taskCount: 1, lastStatus: .completed)
        let chat = ChatState(sessionId: "s1", projectId: "p1", summary: summary)
        fill(chat, with: sample)
        return (appState, chat)
    }
}

#Preview("Chat · answer") {
    let (appState, chat) = ChatPreviewData.make(.answer)
    return ChatView(chat: chat)
        .frame(width: 960, height: 760)
        .environment(appState)
}

#Preview("Chat · troubles") {
    let (appState, chat) = ChatPreviewData.make(.troubles)
    return ChatView(chat: chat)
        .frame(width: 960, height: 1100)
        .environment(appState)
}

#Preview("Chat · narrow") {
    let (appState, chat) = ChatPreviewData.make(.answer)
    return ChatView(chat: chat)
        .frame(width: 368, height: 760)
        .environment(\.isCompactChat, true)
        .environment(appState)
}
