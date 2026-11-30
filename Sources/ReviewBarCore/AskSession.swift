import Foundation

/// One item's Ask Claude conversation: runs `claude -p` per question, resuming the item's
/// session until the item changes substantially, and saves the conversation after every turn.
public actor AskSession {
    public private(set) var conversation: Conversation
    private let store: ConversationStore
    private var config: Config
    private let binaryPath: String
    private let makeProcess: @Sendable () -> LineProcess
    private let environment: [String: String]

    private var running: LineProcess?
    private var isRunning = false
    private var stopRequested = false

    static let sessionExpired = "Session expired; your next question starts a new conversation."
    static let noResult = "claude ended without a result"
    static let updateInterval: TimeInterval = 0.1

    public init(
        conversation: Conversation, store: ConversationStore, config: Config, binaryPath: String,
        makeProcess: @escaping @Sendable () -> LineProcess, environment: [String: String]
    ) {
        self.conversation = conversation
        self.store = store
        self.config = config
        self.binaryPath = binaryPath
        self.makeProcess = makeProcess
        self.environment = Self.childEnvironment(environment)
    }

    /// The `claude` child gets no GitHub tokens or gh settings, and only the system directories on
    /// PATH. The allowed `--gh-*` lookups get their own token via `GitHubAPI` (gh by absolute path).
    static func childEnvironment(_ environment: [String: String]) -> [String: String] {
        var env = environment.filter { key, _ in
            !key.hasPrefix("GH_") && key != "GITHUB_TOKEN" && key != "GITHUB_ENTERPRISE_TOKEN"
        }
        env["PATH"] = "/usr/bin:/bin"
        return env
    }

    /// Model/effort changes from Settings apply to the next question (a resumed session included).
    public func setConfig(_ config: Config) { self.config = config }

    public func ask(
        _ question: String, item: InboxItem, ask: Ask, handle: String, diff: String?,
        onUpdate: @escaping @Sendable (Conversation) async -> Void
    ) async {
        // One turn at a time: the actor is re-entered at every await below.
        guard !isRunning else { return }
        isRunning = true
        stopRequested = false
        let current = ChangeBaseline(item: item, latestAsk: ask.at)
        let mode: AskSessionMode
        var stdin = Data()
        if let id = conversation.sessionID, let baseline = conversation.baseline,
            !isSubstantialChange(from: baseline, to: current)
        {
            mode = .resume(id)
        } else {
            conversation.previousTurns += conversation.turns
            conversation.turns = []
            let id = UUID().uuidString
            conversation.sessionID = id
            conversation.baseline = current
            mode = .new(id)
            stdin = Data(AskContext.renderedStdin(item: item, ask: ask, handle: handle, diff: diff).utf8)
        }

        let startedAt = Date()
        conversation.turns.append(Turn(question: question, answer: "", startedAt: startedAt, status: .running))
        let index = conversation.turns.count - 1
        await onUpdate(conversation)

        var outcome: (status: TurnStatus, error: String?)?
        var sessionMissing = false
        var sawInit = false
        if !stopRequested {
            let process = makeProcess()
            running = process
            let args = AskArguments.build(config: config, binaryPath: binaryPath, session: mode, question: question)
            var afterLookup = false
            var lastUpdate = Date.distantPast
            do {
                for try await line in process.start(arguments: args, stdin: stdin, environment: environment) {
                    switch parseStreamLine(line) {
                    case .textDelta(let text):
                        if afterLookup && !conversation.turns[index].answer.isEmpty {
                            conversation.turns[index].answer += "\n\n"
                        }
                        afterLookup = false
                        conversation.turns[index].answer += text
                    case .toolUse(_, let summary):
                        conversation.turns[index].lookups.append(summary)
                        afterLookup = true
                    case .result(let isError, let text, _):
                        if isError {
                            if Self.saysSessionMissing(text) { sessionMissing = true }
                            outcome = (.failed, text)
                        } else {
                            outcome = (.done, nil)
                        }
                    case .sessionInit:
                        sawInit = true
                    case .other:
                        continue
                    }
                    if Date().timeIntervalSince(lastUpdate) >= Self.updateInterval {
                        lastUpdate = Date()
                        await onUpdate(conversation)
                    }
                }
            } catch AskError.sessionMissing {
                sessionMissing = true
            } catch AskError.failed(let message) where Self.saysSessionMissing(message) {
                sessionMissing = true
            } catch {
                if outcome == nil && !stopRequested { outcome = (.failed, Self.message(for: error)) }
            }
            running = nil
        }

        if sessionMissing {
            outcome = (.failed, Self.sessionExpired)
            conversation.sessionID = nil
        } else if case .new = mode, !sawInit, outcome?.status != .done {
            // The CLI never created the session; don't try to resume it next time.
            conversation.sessionID = nil
        }
        let final = outcome ?? (stopRequested ? (.stopped, nil) : (.failed, Self.noResult))
        conversation.turns[index].status = final.status
        conversation.turns[index].error = final.error
        conversation.turns[index].duration = Date().timeIntervalSince(startedAt)
        isRunning = false
        stopRequested = false
        do {
            try store.save(conversation)
        } catch {
            conversation.turns[index].error = "Couldn't save conversation: \(error.localizedDescription)"
        }
        await onUpdate(conversation)
    }

    /// Stops the running turn (terminate, SIGKILL after 2 s); the partial answer is kept.
    public func stop() {
        guard isRunning else { return }
        stopRequested = true
        running?.stop()
    }

    private static func saysSessionMissing(_ text: String) -> Bool {
        text.range(of: "No conversation found", options: .caseInsensitive) != nil
    }

    private static func message(for error: Error) -> String {
        switch error {
        case AskError.failed(let message): return message
        case AskError.claudeNotFound: return "claude not found"
        case AskError.sessionMissing: return sessionExpired
        default: return error.localizedDescription
        }
    }
}
