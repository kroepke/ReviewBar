import Foundation
import ReviewBarCore

@main
enum Entry {
    static func main() {
        let mode: CommandMode
        switch parseCommand(CommandLine.arguments) {
        case .failure(let error):
            fail("error: \(error.message)", code: 2)
        case .success(let parsed):
            mode = parsed
        }
        switch mode {
        case .app:
            ReviewBarApp.main()
        case .dump(let withSummaries):
            run(failureCode: 1) { try await dump(withSummaries: withSummaries) }
        case .ghRead(let owner, let repo, let path, let ref):
            run(failureCode: 1) {
                let text = try await GitHubAPI().contents(owner: owner, repo: repo, path: path, ref: ref)
                print(text)
            }
        case .ghPR(let owner, let repo, let number):
            run(failureCode: 1) { print(try await GitHubAPI().pullSummary(owner: owner, repo: repo, number: number)) }
        case .ghPRDiff(let owner, let repo, let number):
            run(failureCode: 1) { print(try await GitHubAPI().pullDiff(owner: owner, repo: repo, number: number)) }
        case .ghIssue(let owner, let repo, let number):
            run(failureCode: 1) { print(try await GitHubAPI().issueSummary(owner: owner, repo: repo, number: number)) }
        case .ghSearch(let kind, let query):
            run(failureCode: 1) { print(try await GitHubAPI().searchSummary(query, kind: kind)) }
        case .ask(let owner, let repo, let number, let question, let resume):
            run(failureCode: 1) {
                try await ask(owner: owner, repo: repo, number: number, question: question, resume: resume)
            }
        }
    }

    /// The command-line modes refuse to run on a broken config.json instead of guessing.
    private static func loadConfigOrFail() -> Config {
        let load = ConfigStore().load()
        if let message = load.problemMessage() { fail("error: \(message)", code: 1) }
        return load.config
    }

    private static func fail(_ message: String, code: Int32) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(code)
    }

    private static func run(failureCode: Int32, _ body: @escaping @Sendable () async throws -> Void) -> Never {
        Task {
            do {
                try await body()
                exit(0)
            } catch let error as ReadError {
                fail("error: \(error.localizedDescription)", code: 2)
            } catch {
                fail("error: \(error.localizedDescription)", code: failureCode)
            }
        }
        dispatchMain()
    }

    private static func dump(withSummaries: Bool) async throws {
        let config = loadConfigOrFail()
        let store = StateStore(url: StateStore.defaultURL)
        var state = store.load()
        let api = GitHubAPI()
        let fetched = try await Refresher(api: api, teams: config.watchedTeams).fetch()

        let now = Date()
        for item in fetched.personal { state.lastSeen[item.id] = now }
        for items in fetched.itemsByTeam.values { for item in items { state.lastSeen[item.id] = now } }

        func build() -> InboxSnapshot {
            buildInbox(
                itemsByTeam: fetched.itemsByTeam, personal: fetched.personal,
                teams: fetched.teams, state: state, now: now)
        }
        var snapshot = build()

        if withSummaries {
            if let runner = ProcessClaudeRunner() {
                let queue = SummaryQueue(summarizer: Summarizer(runner: runner))
                let collected = Collected()
                await queue.setOnResult { id, summary in await collected.add(id, summary) }
                for var job in summaryJobs(snapshot, state: state) {
                    let item = job.input.item
                    let planned = state.summaries[job.id]
                    if item.isPR {
                        job.input.diff = try? await api.diff(
                            owner: item.owner, repo: item.repo, number: item.number)
                    }
                    guard jobStillWanted(planned: planned, current: state.summaries[job.id]) else { continue }
                    await queue.enqueue(job)
                }
                await queue.waitUntilIdle()
                for (id, summary) in await collected.results { state.summaries[id] = summary }
                snapshot = build()
            } else {
                FileHandle.standardError.write(Data("error: claude not found\n".utf8))
            }
        }

        state.prune(now: now)
        try store.save(state)
        for line in dumpLines(snapshot) { print(line) }
    }

    private static func ask(owner: String, repo: String, number: Int, question: String, resume: Bool) async throws {
        let config = loadConfigOrFail()
        let process: StreamingProcess
        do { process = try StreamingProcess.claude() } catch { fail("error: claude not found", code: 1) }
        let api = GitHubAPI()
        let fetched = try await Refresher(api: api, teams: config.watchedTeams).fetch()
        let snapshot = buildInbox(
            itemsByTeam: fetched.itemsByTeam, personal: fetched.personal, teams: fetched.teams,
            state: StateStore(url: StateStore.defaultURL).load(), now: Date())

        func matches(_ item: InboxItem) -> Bool {
            item.owner.caseInsensitiveCompare(owner) == .orderedSame
                && item.repo.caseInsensitiveCompare(repo) == .orderedSame && item.number == number
        }
        var found: (item: InboxItem, classification: Classification?, handle: String)?
        for team in snapshot.teams {
            for entries in team.entries.values {
                if let entry = entries.first(where: { matches($0.item) }) {
                    found = (entry.item, entry.classification, team.team.handle)
                }
            }
        }
        if found == nil, let item = snapshot.forYou.first(where: matches) {
            found = (item, nil, "@\(try await api.currentLogin())")
        }
        guard let (item, classification, handle) = found else {
            fail("error: \(owner)/\(repo)#\(number) is not in the current inbox", code: 1)
        }
        let askText = classification?.latestAsk ?? Ask(at: item.createdAt, text: noAskText)
        let diff = item.isPR ? try? await api.diff(owner: item.owner, repo: item.repo, number: item.number) : nil

        let store = ConversationStore(directory: ConversationStore.defaultDirectory)
        var conversation = store.load(itemID: item.id) ?? Conversation(itemID: item.id, sessionID: nil)
        if !resume { conversation.sessionID = nil }
        let session = AskSession(
            conversation: conversation, store: store, config: config,
            binaryPath: Bundle.main.executableURL!.resolvingSymlinksInPath().path,
            makeProcess: { process }, environment: ProcessInfo.processInfo.environment)
        let printer = StreamPrinter()
        await session.ask(
            question, item: item, ask: askText, handle: handle, diff: diff,
            onUpdate: { await printer.show($0.turns.last) })
        guard let turn = await session.conversation.turns.last else { return }
        await printer.show(turn)
        await printer.finishLine()
        if turn.status != .failed, let error = turn.error {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        }
        switch turn.status {
        case .done, .running:
            print("done in \(Int((turn.duration ?? 0).rounded()))s, \(turn.lookups.count) lookups")
        case .stopped:
            print("stopped")
        case .failed:
            fail("failed: \(turn.error ?? "unknown error")", code: 1)
        }
    }

    /// Prints what is new in the running turn: answer text as it grows, each lookup on its own line.
    private actor StreamPrinter {
        private var printed = ""
        private var lookups = 0
        private var atLineStart = true

        func show(_ turn: Turn?) {
            guard let turn else { return }
            if turn.answer.hasPrefix(printed), turn.answer.count > printed.count {
                write(String(turn.answer.dropFirst(printed.count)))
                printed = turn.answer
            }
            for lookup in turn.lookups.dropFirst(lookups) {
                finishLine()
                write("→ \(lookup)\n")
            }
            lookups = turn.lookups.count
        }

        func finishLine() {
            if !atLineStart { write("\n") }
        }

        private func write(_ text: String) {
            FileHandle.standardOutput.write(Data(text.utf8))
            if let last = text.last { atLineStart = last == "\n" }
        }
    }

    private actor Collected {
        var results: [String: CachedSummary] = [:]
        func add(_ id: String, _ s: CachedSummary) { results[id] = s }
    }
}
