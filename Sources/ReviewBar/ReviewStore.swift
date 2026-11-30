import AppKit
import Foundation
import ReviewBarCore

/// A sidebar row in the main window. `team` is the team handle, `"@org/slug"`.
enum SidebarItem: Hashable {
    case tier(team: String, Tier)
    case forYou
}

/// One item as the main window shows it. `entry` and `team` are nil for "For you" items.
struct DetailItem: Identifiable {
    var item: InboxItem
    var entry: InboxEntry?
    var team: TeamContext?
    /// Who the summary and Ask are worded for: the team handle, or `@<login>`.
    /// Empty for "For you" items until the login is known; handle-dependent actions wait for it.
    var handle: String

    var id: String { item.id }
}

@MainActor
final class ReviewStore: ObservableObject {
    @Published private(set) var snapshot: InboxSnapshot?
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isLoading = false
    /// Main window: selected item and sidebar row.
    @Published var selectedID: String?
    @Published var sidebarSelection: SidebarItem
    /// The signed-in GitHub user, for wording "For you" summaries.
    @Published private(set) var login: String?
    /// Item ids whose summary was requested from the window and hasn't come back yet.
    @Published private(set) var summarizing: Set<String> = []
    /// Ask Claude conversations updated in this run, by item id (others load lazily from disk).
    @Published private(set) var conversations: [String: Conversation] = [:]
    /// Item ids with an Ask turn in flight (from the click, including the diff fetch, to the end).
    @Published private(set) var asking: Set<String> = []

    /// The live store, for the app delegate to stop running asks on quit.
    static weak var shared: ReviewStore?

    /// Menu bar number: "Needs our input" items across teams.
    var badge: Int { snapshot?.badge ?? 0 }

    /// Current settings; change them only through `updateConfig`.
    @Published private(set) var config: Config
    /// Full message when config.json can't be used; team data stays off until it's fixed.
    @Published private(set) var configProblem: String?
    /// The Settings page to show when Settings is opened from code.
    @Published var settingsTab: SettingsTab = .teams
    /// First run: no team choice saved yet (and the file isn't broken).
    var needsTeamSelection: Bool { configProblem == nil && config.teams == nil }

    private let configStore = ConfigStore()
    private let api = GitHubAPI()
    private var refresher: Refresher
    /// Teams changed while a refresh was running: refresh again when it ends.
    private var pendingRefresh = false
    private let stateStore = StateStore(url: StateStore.defaultURL)
    private var state: UserState
    private var lastFetch: FetchResult?
    /// nil when `claude` isn't installed: cards keep their fallback text.
    private var queue: SummaryQueue?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private let conversationStore = ConversationStore(directory: ConversationStore.defaultDirectory)
    /// Conversations read from disk but not yet touched in this run (nil = no file).
    private var loadedConversations: [String: Conversation?] = [:]
    /// One session per item, kept for the app's lifetime so switching items doesn't stop a run.
    private var askSessions: [String: AskSession] = [:]
    /// Each session's process, so quitting can terminate children synchronously.
    private var askProcesses: [String: StreamingProcess] = [:]
    /// Stop pressed before the session started its turn (while the diff was being fetched).
    private var stopBeforeStart: Set<String> = []
    /// false when the `claude` CLI isn't installed; the Ask input is replaced by a note.
    /// Re-checked on every refresh and when Settings opens (`recheckClaude`).
    @Published private(set) var canAsk = false
    /// Path of the `claude` binary found, for the General settings page.
    @Published private(set) var claudePath: String?

    init() {
        let load = ConfigStore().load()
        config = load.config
        configProblem = load.problemMessage()
        refresher = Refresher(api: api, teams: load.problem == nil ? load.config.watchedTeams : [])
        state = stateStore.load()
        sidebarSelection = load.config.watchedTeams.first.map { .tier(team: "@\($0)", .needsInput) } ?? .forYou
        Self.shared = self

        Task { [weak self] in await self?.start() }

        scheduleTimer()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    private func start() async {
        await recheckClaude()
        await refresh()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: config.refreshMinutes * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
    }

    // MARK: - Settings

    /// Applies a settings change: saves config.json, then refreshes / restarts the timer / updates
    /// Ask sessions as needed. Returns an error message (and changes nothing) when saving fails.
    @discardableResult
    func updateConfig(_ change: (inout Config) -> Void) -> String? {
        var next = config
        change(&next)
        guard next != config else { return nil }
        do {
            try configStore.save(next)
        } catch ConfigError.unreadable(let reason) {
            configProblem = ConfigLoad(config: config, problem: reason).problemMessage()
            return configProblem
        } catch {
            return "Couldn't save config.json: \(error.localizedDescription)"
        }
        let old = config
        config = next
        if next.teams != old.teams {
            refresher = Refresher(api: api, teams: next.watchedTeams)
            requestRefresh()
        }
        if next.refreshMinutes != old.refreshMinutes { scheduleTimer() }
        if next.askModel != old.askModel || next.askEffort != old.askEffort {
            for session in askSessions.values { Task { await session.setConfig(next) } }
        }
        return nil
    }

    /// The signed-in user's GitHub teams, for the Teams settings page.
    func userTeams() async throws -> [String] { try await api.userTeams() }

    /// Refresh now, or right after the refresh that's running (which may use outdated teams).
    private func requestRefresh() {
        if isLoading { pendingRefresh = true } else { Task { await refresh() } }
    }

    /// Re-reads config.json for problems (Settings opened); a fixed file is picked up here.
    func reloadConfigProblem() {
        let load = configStore.load()
        let wasBroken = configProblem != nil
        configProblem = load.problemMessage()
        if wasBroken, configProblem == nil {
            config = load.config
            refresher = Refresher(api: api, teams: config.watchedTeams)
            scheduleTimer()
            requestRefresh()
        }
    }

    /// Finds (or loses) the `claude` CLI without a restart: enables summaries and Ask when it appears.
    func recheckClaude() async {
        let path = ProcessClaudeRunner.findExecutable()?.path
        claudePath = path
        canAsk = path != nil
        if path != nil, queue == nil, let runner = ProcessClaudeRunner() {
            let q = SummaryQueue(summarizer: Summarizer(runner: runner))
            await q.setOnResult { [weak self] id, summary in await self?.applySummary(id, summary) }
            queue = q
        } else if path == nil {
            queue = nil
        }
    }

    /// Called when the panel opens; avoids hammering the search API (30 req/min limit).
    func refreshIfStale() async {
        if let lastUpdated, Date().timeIntervalSince(lastUpdated) < 60 { return }
        await refresh()
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        defer {
            isLoading = false
            if pendingRefresh {
                pendingRefresh = false
                Task { await refresh() }
            }
        }
        await recheckClaude()

        let fetched: FetchResult
        do {
            fetched = try await refresher.fetch()
        } catch {
            // Keep the previous inbox and leave state.json alone.
            errorMessage = error.localizedDescription
            return
        }

        // Cached by GitHubAPI after a successful fetch, so this costs no request.
        if login == nil { login = try? await api.currentLogin() }

        let now = Date()
        for item in fetched.personal { state.lastSeen[item.id] = now }
        for items in fetched.itemsByTeam.values { for item in items { state.lastSeen[item.id] = now } }
        lastFetch = fetched
        rebuild()
        lastUpdated = now
        errorMessage = nil
        state.prune(now: now)
        persist()

        guard let queue, let snapshot else { return }
        for var job in summaryJobs(snapshot, state: state) {
            let item = job.input.item
            let planned = state.summaries[job.id]
            if item.isPR {
                job.input.diff = try? await api.diff(owner: item.owner, repo: item.repo, number: item.number)
            }
            guard jobStillWanted(planned: planned, current: state.summaries[job.id]) else { continue }
            await queue.enqueue(job)
        }
    }

    func markDone(_ entry: InboxEntry) {
        state.done[entry.id] = Mark(at: Date(), until: nil, baseline: baseline(entry))
        persist()
        rebuild()
    }

    func snooze(_ entry: InboxEntry, for duration: TimeInterval) {
        let now = Date()
        state.snoozed[entry.id] = Mark(at: now, until: now.addingTimeInterval(duration), baseline: baseline(entry))
        persist()
        rebuild()
    }

    func undo(_ entry: InboxEntry) {
        state.done[entry.id] = nil
        state.snoozed[entry.id] = nil
        persist()
        rebuild()
    }

    // MARK: - Main window

    func entries(for selection: SidebarItem) -> [DetailItem] {
        guard let snapshot else { return [] }
        switch selection {
        case .forYou:
            return snapshot.forYou.map {
                DetailItem(item: $0, entry: nil, team: nil, handle: login.map { "@\($0)" } ?? "")
            }
        case .tier(let handle, let tier):
            guard let team = snapshot.teams.first(where: { $0.id == handle }) else { return [] }
            return (team.entries[tier] ?? []).map {
                DetailItem(item: $0.item, entry: $0, team: team.team, handle: team.team.handle)
            }
        }
    }

    /// Selects `id` and the sidebar row that holds it (a team tier first, else "For you").
    func open(_ id: String?) {
        selectedID = id
        guard let id, let snapshot else { return }
        for team in snapshot.teams {
            for tier in Tier.allCases where team.entries[tier]?.contains(where: { $0.id == id }) == true {
                sidebarSelection = .tier(team: team.id, tier)
                return
            }
        }
        if snapshot.forYou.contains(where: { $0.id == id }) { sidebarSelection = .forYou }
    }

    /// The cached summary for any item, "For you" ones included.
    func summary(for id: String) -> CachedSummary? { state.summaries[id] }

    /// Summarizes `d` when it has no current summary (any tier, "For you" too).
    func ensureSummary(_ d: DetailItem) { enqueueSummary(d, force: false) }

    func regenerateSummary(_ d: DetailItem) { enqueueSummary(d, force: true) }

    private func enqueueSummary(_ d: DetailItem, force: Bool) {
        guard let queue, !summarizing.contains(d.id) else { return }
        // "For you" summaries are worded for the user; wait until we know who that is.
        guard !d.handle.isEmpty else { return }
        guard let newJob = summaryJob(
            for: d.item, classification: d.entry?.classification, handle: d.handle, state: state,
            force: force)
        else { return }
        summarizing.insert(newJob.id)
        let planned = state.summaries[newJob.id]
        Task {
            var job = newJob
            let item = job.input.item
            if item.isPR {
                job.input.diff = try? await api.diff(owner: item.owner, repo: item.repo, number: item.number)
            }
            guard jobStillWanted(planned: planned, current: state.summaries[job.id]) else {
                summarizing.remove(job.id)
                return
            }
            await queue.enqueue(job)
        }
    }

    private func applySummary(_ id: String, _ summary: CachedSummary) {
        summarizing.remove(id)
        state.summaries[id] = summary
        persist()
        rebuild()
    }

    // MARK: - Ask Claude

    func conversation(for id: String) -> Conversation? {
        if let live = conversations[id] { return live }
        if let cached = loadedConversations[id] { return cached }
        let loaded = conversationStore.load(itemID: id)
        loadedConversations[id] = .some(loaded)
        return loaded
    }

    func isAsking(_ id: String) -> Bool { asking.contains(id) }

    func ask(_ question: String, about d: DetailItem) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !d.handle.isEmpty, !asking.contains(d.id),
            let session = askSession(for: d.id)
        else { return }
        asking.insert(d.id)
        stopBeforeStart.remove(d.id)
        let item = d.item
        let askText = d.entry?.classification.latestAsk ?? Ask(at: item.createdAt, text: noAskText)
        let handle = d.handle
        Task {
            let diff = item.isPR
                ? try? await api.diff(owner: item.owner, repo: item.repo, number: item.number) : nil
            if stopBeforeStart.remove(item.id) == nil {
                await session.ask(
                    question, item: item, ask: askText, handle: handle, diff: diff,
                    onUpdate: { conversation in await self.applyConversation(conversation) })
            }
            asking.remove(item.id)
        }
    }

    func stopAsk(_ id: String) {
        guard asking.contains(id) else { return }
        stopBeforeStart.insert(id)
        guard let session = askSessions[id] else { return }
        Task { await session.stop() }
    }

    /// Terminates every running Ask child right away (app quit).
    func stopAllAsks() {
        for process in askProcesses.values { process.stop() }
    }

    private func applyConversation(_ conversation: Conversation) {
        let id = conversation.itemID
        conversations[id] = conversation
        // A Stop that may have reached the session before its turn began: repeat it (idempotent).
        if stopBeforeStart.remove(id) != nil, conversation.turns.last?.status == .running {
            let session = askSessions[id]
            Task { await session?.stop() }
        }
    }

    private func askSession(for id: String) -> AskSession? {
        if let session = askSessions[id] { return session }
        guard let process = try? StreamingProcess.claude() else { return nil }
        let session = AskSession(
            conversation: conversation(for: id) ?? Conversation(itemID: id, sessionID: nil),
            store: conversationStore, config: config,
            binaryPath: Bundle.main.executableURL!.resolvingSymlinksInPath().path,
            makeProcess: { process }, environment: ProcessInfo.processInfo.environment)
        askSessions[id] = session
        askProcesses[id] = process
        return session
    }

    private func baseline(_ entry: InboxEntry) -> ChangeBaseline {
        ChangeBaseline(item: entry.item, latestAsk: entry.classification.latestAsk?.at)
    }

    /// Re-tiers the last fetch against the current state; no network.
    private func rebuild() {
        guard let fetched = lastFetch else { return }
        snapshot = buildInbox(
            itemsByTeam: fetched.itemsByTeam, personal: fetched.personal,
            teams: fetched.teams, state: state, now: Date())
    }

    private func persist() {
        do {
            try stateStore.save(state)
            // Conversations live as long as their item's lastSeen entry (30-day rule).
            if !state.lastSeen.isEmpty { conversationStore.prune(keeping: Set(state.lastSeen.keys)) }
        } catch {
            errorMessage = "Couldn't save state: \(error.localizedDescription)"
        }
    }
}

/// Pages of the Settings window.
enum SettingsTab: Hashable {
    case teams, general
}
