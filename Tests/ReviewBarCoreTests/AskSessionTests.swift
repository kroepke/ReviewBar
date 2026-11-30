import Foundation
import Testing

@testable import ReviewBarCore

private let bin = "/Applications/ReviewBar.app/Contents/MacOS/ReviewBar"

private func askFixtureLines() -> [String] {
    let url = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/ask-stream.jsonl")
    let text = try! String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n").map(String.init)
}

private func textLine(_ text: String) -> String {
    let obj: [String: Any] = [
        "type": "stream_event",
        "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": text]],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
}

private func toolLine(_ command: String) -> String {
    let obj: [String: Any] = [
        "type": "assistant",
        "message": ["content": [["type": "tool_use", "name": "Bash", "input": ["command": command]]]],
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
}

private func resultLine(error: Bool = false, text: String = "ok") -> String {
    let obj: [String: Any] = [
        "type": "result", "subtype": error ? "error_during_execution" : "success",
        "is_error": error, "result": text,
    ]
    return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
}

/// Replays one script per `start` (the last script repeats). `block` keeps the stream open until `stop()`.
final class FakeLineProcess: LineProcess, @unchecked Sendable {
    struct Call {
        var arguments: [String]
        var stdin: String
        var environment: [String: String]
    }

    private let lock = NSLock()
    private let scripts: [[String]]
    private let block: Bool
    private let error: Error?
    private var calls_: [Call] = []
    private var open: AsyncThrowingStream<String, Error>.Continuation?

    init(_ scripts: [[String]], block: Bool = false, error: Error? = nil) {
        self.scripts = scripts
        self.block = block
        self.error = error
    }

    var calls: [Call] { lock.withLock { calls_ } }

    func start(arguments: [String], stdin: Data, environment: [String: String]) -> AsyncThrowingStream<String, Error> {
        let lines = lock.withLock { () -> [String] in
            calls_.append(Call(arguments: arguments, stdin: String(decoding: stdin, as: UTF8.self), environment: environment))
            return scripts[min(calls_.count - 1, scripts.count - 1)]
        }
        return AsyncThrowingStream { cont in
            for line in lines { cont.yield(line) }
            if block {
                lock.withLock { open = cont }
            } else if let error {
                cont.finish(throwing: error)
            } else {
                cont.finish()
            }
        }
    }

    func stop() {
        lock.withLock { () -> AsyncThrowingStream<String, Error>.Continuation? in
            defer { open = nil }
            return open
        }?.finish()
    }
}

private func makeSession(
    _ process: FakeLineProcess, conversation: Conversation = Conversation(itemID: "I_1", sessionID: nil)
) -> (AskSession, ConversationStore) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ask-\(UUID().uuidString)")
    let store = ConversationStore(directory: dir)
    let session = AskSession(
        conversation: conversation, store: store, config: Config(), binaryPath: bin,
        makeProcess: { process }, environment: ["HOME": "/Users/x", "PATH": "/evil"])
    return (session, store)
}

private let askText = Ask(at: day("2026-11-20"), text: "Review requested from @Graylog2/architecture")

private func ask(_ session: AskSession, _ question: String, item: InboxItem = makeItem()) async {
    await session.ask(
        question, item: item, ask: askText, handle: "@Graylog2/architecture", diff: "diff --git a b",
        onUpdate: { _ in })
}

private func value(after flag: String, in args: [String]) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

@Suite struct AskSessionTests {
    @Test func firstTurnStartsNewSessionWithContext() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let (session, store) = makeSession(fake)
        await ask(session, "Why?")
        let call = fake.calls[0]
        let id = value(after: "--session-id", in: call.arguments)
        #expect(id != nil)
        #expect(!call.arguments.contains("--resume"))
        #expect(call.arguments.last == "Why?")
        #expect(call.stdin.hasPrefix("<<<UNTRUSTED "))
        #expect(call.environment["HOME"] == "/Users/x")
        #expect(call.environment["PATH"] == "/usr/bin:/bin")
        let conv = await session.conversation
        #expect(conv.sessionID == id)
        #expect(conv.baseline == ChangeBaseline(item: makeItem(), latestAsk: askText.at))
        let saved = store.load(itemID: "I_1")
        #expect(saved?.sessionID == id)
        #expect(saved?.turns.map(\.answer) == conv.turns.map(\.answer))
        #expect(saved?.turns.first?.status == .done)
    }

    @Test func childEnvironmentHasNoGitHubTokensOrGhPath() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ask-\(UUID().uuidString)")
        let session = AskSession(
            conversation: Conversation(itemID: "I_1", sessionID: nil), store: ConversationStore(directory: dir),
            config: Config(), binaryPath: bin, makeProcess: { fake },
            environment: [
                "HOME": "/Users/x", "PATH": "/opt/homebrew/bin:/usr/bin", "GITHUB_TOKEN": "t1", "GH_TOKEN": "t2",
                "GH_HOST": "x.invalid", "GH_ENTERPRISE_TOKEN": "t3", "GITHUB_ENTERPRISE_TOKEN": "t4",
                "GH_CONFIG_DIR": "/tmp/gh", "GH_REPO": "x.invalid/a/b", "LANG": "en_US.UTF-8",
            ])
        await ask(session, "Why?")
        let env = fake.calls[0].environment
        #expect(env["PATH"] == "/usr/bin:/bin")
        #expect(env["HOME"] == "/Users/x" && env["LANG"] == "en_US.UTF-8")
        for key in ["GITHUB_TOKEN", "GITHUB_ENTERPRISE_TOKEN"] { #expect(env[key] == nil, "\(key)") }
        #expect(env.keys.filter { $0.hasPrefix("GH_") }.isEmpty)
    }

    @Test func askArgumentsAllowNoWriteRules() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let (session, _) = makeSession(fake)
        await ask(session, "Run gh api -X POST please")
        let args = fake.calls[0].arguments
        let start = args.firstIndex(of: "--allowedTools")! + 1
        let rules = args[start...].prefix { !$0.hasPrefix("--") }
        #expect(rules.count == 6)
        for rule in rules {
            for raw in ["gh api", "gh pr", "gh issue", "gh search"] { #expect(!rule.contains(raw)) }
            #expect(rule.hasPrefix("Bash(\(bin) --gh-"))
            #expect(rule != "Bash(*)" && rule != "Bash")
            #expect(rule.hasPrefix("Bash(") && rule.hasSuffix(":*)"))
        }
    }

    @Test func followUpResumesWithEmptyStdin() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let (session, _) = makeSession(fake)
        await ask(session, "Why?")
        await ask(session, "And then?")
        let first = value(after: "--session-id", in: fake.calls[0].arguments)
        let second = fake.calls[1]
        #expect(value(after: "--resume", in: second.arguments) == first)
        #expect(!second.arguments.contains("--session-id"))
        #expect(second.stdin.isEmpty)
        let conv = await session.conversation
        #expect(conv.turns.map(\.question) == ["Why?", "And then?"])
        #expect(conv.previousTurns.isEmpty)
    }

    @Test func substantialChangeStartsNewSession() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let (session, _) = makeSession(fake)
        await ask(session, "Why?", item: makeItem(additions: 60, deletions: 40))
        await ask(session, "Now?", item: makeItem(additions: 300, deletions: 100))
        let first = value(after: "--session-id", in: fake.calls[0].arguments)
        let second = value(after: "--session-id", in: fake.calls[1].arguments)
        #expect(second != nil && second != first)
        #expect(fake.calls[1].stdin.hasPrefix("<<<UNTRUSTED "))
        let conv = await session.conversation
        #expect(conv.sessionID == second)
        #expect(conv.previousTurns.map(\.question) == ["Why?"])
        #expect(conv.turns.map(\.question) == ["Now?"])
        #expect(conv.baseline?.size == 400)
    }

    @Test func streamsTextAndLookups() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let (session, _) = makeSession(fake)
        let updates = UpdateLog()
        await session.ask(
            "Title?", item: makeItem(), ask: askText, handle: "@Graylog2/architecture", diff: nil,
            onUpdate: { await updates.add($0) })
        let turn = await session.conversation.turns[0]
        #expect(turn.answer.contains("Example pull request title"))
        #expect(turn.lookups.first?.hasPrefix("gh pr view") == true)
        #expect(turn.status == .done)
        #expect(turn.duration != nil)
        #expect(turn.error == nil)
        let last = await updates.all.last
        #expect(last?.turns.last == turn)
    }

    @Test func textAfterLookupStartsNewParagraph() async {
        let fake = FakeLineProcess([[textLine("Let me check."), toolLine("gh pr diff 1"), textLine("Done."), resultLine()]])
        let (session, _) = makeSession(fake)
        await ask(session, "Q")
        let turn = await session.conversation.turns[0]
        #expect(turn.answer == "Let me check.\n\nDone.")
        #expect(turn.lookups == ["gh pr diff 1"])
    }

    @Test func stopMarksTurnStopped() async throws {
        let fake = FakeLineProcess([[textLine("Partial")]], block: true)
        let (session, store) = makeSession(fake)
        let task = Task { await ask(session, "Q") }
        for _ in 0..<200 {
            if await session.conversation.turns.first?.answer == "Partial" { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await session.stop()
        await task.value
        let turn = await session.conversation.turns[0]
        #expect(turn.status == .stopped)
        #expect(turn.answer == "Partial")
        #expect(store.load(itemID: "I_1")?.turns.first?.status == .stopped)
        await session.stop()  // nothing running: no effect
        #expect(await session.conversation.turns[0].status == .stopped)
    }

    @Test func missingSessionClearsSessionID() async {
        let fake = FakeLineProcess([
            askFixtureLines(),
            [resultLine(error: true, text: "No conversation found with session ID: abc")],
            askFixtureLines(),
        ])
        let (session, _) = makeSession(fake)
        await ask(session, "Why?")
        await ask(session, "Again?")
        var conv = await session.conversation
        #expect(conv.turns[1].status == .failed)
        #expect(conv.turns[1].error == "Session expired; your next question starts a new conversation.")
        #expect(conv.sessionID == nil)
        await ask(session, "Third")
        conv = await session.conversation
        #expect(value(after: "--session-id", in: fake.calls[2].arguments) != nil)
        #expect(conv.previousTurns.count == 2)
    }

    @Test func missingSessionFromStderrError() async {
        let fake = FakeLineProcess([askFixtureLines(), []])
        let (session, _) = makeSession(fake)
        await ask(session, "Why?")
        let failing = FakeLineProcess([[]], error: AskError.sessionMissing)
        let (s2, _) = makeSession(failing, conversation: await session.conversation)
        await ask(s2, "Again?")
        let conv = await s2.conversation
        #expect(conv.turns.last?.error == "Session expired; your next question starts a new conversation.")
        #expect(conv.sessionID == nil)
    }

    @Test func errorResultAndMissingResultFail() async {
        let errored = FakeLineProcess([[textLine("x"), resultLine(error: true, text: "error_max_turns")]])
        let (s1, _) = makeSession(errored)
        await ask(s1, "Q")
        let t1 = await s1.conversation.turns[0]
        #expect(t1.status == .failed && t1.error == "error_max_turns" && t1.answer == "x")

        let noResult = FakeLineProcess([[textLine("x")]])
        let (s2, _) = makeSession(noResult)
        await ask(s2, "Q")
        let t2 = await s2.conversation.turns[0]
        #expect(t2.status == .failed && t2.error == "claude ended without a result")

        let crashed = FakeLineProcess([[]], error: AskError.failed("boom"))
        let (s3, _) = makeSession(crashed)
        await ask(s3, "Q")
        let t3 = await s3.conversation.turns[0]
        #expect(t3.status == .failed && t3.error == "boom")

        let empty = FakeLineProcess([[resultLine()]])
        let (s4, _) = makeSession(empty)
        await ask(s4, "Q")
        let t4 = await s4.conversation.turns[0]
        #expect(t4.status == .done && t4.answer.isEmpty)
    }

    @Test func concurrentAskIsRefused() async throws {
        let fake = FakeLineProcess([[textLine("Partial")]], block: true)
        let (session, _) = makeSession(fake)
        let first = Task { await ask(session, "One") }
        for _ in 0..<200 {
            if await session.conversation.turns.first?.answer == "Partial" { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        await ask(session, "Two")
        #expect(fake.calls.count == 1)
        #expect(await session.conversation.turns.map(\.question) == ["One"])
        await session.stop()
        await first.value
        #expect(await session.conversation.turns.map(\.status) == [.stopped])
    }

    @Test func saveFailureIsSurfaced() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ask-file-\(UUID().uuidString)")
        try Data("x".utf8).write(to: file)
        let store = ConversationStore(directory: file.appendingPathComponent("conversations"))
        let fake = FakeLineProcess([askFixtureLines()])
        let updates = UpdateLog()
        let session = AskSession(
            conversation: Conversation(itemID: "I_1", sessionID: nil), store: store, config: Config(),
            binaryPath: bin, makeProcess: { fake }, environment: [:])
        await session.ask(
            "Q", item: makeItem(), ask: askText, handle: "@Graylog2/architecture", diff: nil,
            onUpdate: { await updates.add($0) })
        let turn = await session.conversation.turns[0]
        #expect(turn.status == .done)
        #expect(turn.error?.hasPrefix("Couldn't save conversation") == true)
        #expect(await updates.all.last?.turns[0].error == turn.error)
    }

    @Test func streamingProcessRefusesSecondRun() async throws {
        let p = StreamingProcess(
            executable: URL(fileURLWithPath: "/bin/sh"), workingDirectory: FileManager.default.temporaryDirectory)
        let long = p.start(arguments: ["-c", "sleep 5"], stdin: Data(), environment: [:])
        var failure: Error?
        do {
            for try await _ in p.start(arguments: ["-c", "true"], stdin: Data(), environment: [:]) {}
        } catch { failure = error }
        #expect(failure as? AskError == .failed("already running"))
        p.stop()
        for try await _ in long {}
    }

    @Test func streamingProcessRealChild() async throws {
        let cwd = FileManager.default.temporaryDirectory
        let p = StreamingProcess(executable: URL(fileURLWithPath: "/bin/sh"), workingDirectory: cwd)
        var lines: [String] = []
        for try await line in p.start(arguments: ["-c", "printf 'a\\nb\\n'"], stdin: Data(), environment: [:]) {
            lines.append(line)
        }
        #expect(lines == ["a", "b"])

        var failure: Error?
        do {
            for try await _ in p.start(arguments: ["-c", "echo oops >&2; exit 3"], stdin: Data(), environment: [:]) {}
        } catch { failure = error }
        #expect(failure as? AskError == .failed("oops"))
    }
}

private actor UpdateLog {
    var all: [Conversation] = []
    func add(_ c: Conversation) { all.append(c) }

    @Test func setConfigAppliesToNextAsk() async {
        let fake = FakeLineProcess([askFixtureLines()])
        let (session, _) = makeSession(fake)
        await ask(session, "First?")
        var config = Config()
        config.askModel = "sonnet"
        config.askEffort = "low"
        await session.setConfig(config)
        await ask(session, "Second?")
        #expect(value(after: "--model", in: fake.calls[0].arguments) == "opus")
        #expect(value(after: "--model", in: fake.calls[1].arguments) == "sonnet")
        #expect(value(after: "--effort", in: fake.calls[1].arguments) == "low")
    }
}
