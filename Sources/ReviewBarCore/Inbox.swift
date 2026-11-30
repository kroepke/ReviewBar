import Foundation

public struct InboxEntry: Identifiable, Hashable {
    public var item: InboxItem
    public var classification: Classification
    public var summary: CachedSummary?
    public var alsoAskedOfYou: Bool

    public init(
        item: InboxItem, classification: Classification, summary: CachedSummary?,
        alsoAskedOfYou: Bool
    ) {
        self.item = item
        self.classification = classification
        self.summary = summary
        self.alsoAskedOfYou = alsoAskedOfYou
    }

    public var fallbackText: String { firstSentence(of: item.body) }
    public var id: String { item.id }
}

public struct TeamInbox: Identifiable {
    public var team: TeamContext
    public var entries: [Tier: [InboxEntry]]

    public init(team: TeamContext, entries: [Tier: [InboxEntry]]) {
        self.team = team
        self.entries = entries
    }

    public var id: String { team.handle }
    public var needsInputCount: Int { entries[.needsInput]?.count ?? 0 }
}

public struct InboxSnapshot {
    public var forYou: [InboxItem]
    public var teams: [TeamInbox]

    public init(forYou: [InboxItem], teams: [TeamInbox]) {
        self.forYou = forYou
        self.teams = teams
    }

    public var badge: Int { teams.reduce(0) { $0 + $1.needsInputCount } }
}

/// `itemsByTeam` is keyed by the team string as configured, `"org/slug"`.
public func buildInbox(
    itemsByTeam: [String: [InboxItem]], personal: [InboxItem], teams: [TeamContext],
    state: UserState, now: Date
) -> InboxSnapshot {
    let personalIDs = Set(personal.map(\.id))

    let teamInboxes = teams.map { team -> TeamInbox in
        let items = itemsByTeam["\(team.org)/\(team.slug)"] ?? []
        var grouped: [Tier: [InboxEntry]] = [:]
        for item in items {
            let classification = classify(
                item, team: team, done: state.done[item.id], snoozed: state.snoozed[item.id],
                now: now)
            let entry = InboxEntry(
                item: item, classification: classification, summary: state.summaries[item.id],
                alsoAskedOfYou: personalIDs.contains(item.id) || item.sources.contains(.personal))
            grouped[classification.tier, default: []].append(entry)
        }
        for (tier, entries) in grouped {
            grouped[tier] = entries.sorted { a, b in
                if tier == .needsInput {
                    let x = a.classification.latestAsk?.at ?? .distantFuture
                    let y = b.classification.latestAsk?.at ?? .distantFuture
                    if x != y { return x < y }
                } else if a.item.updatedAt != b.item.updatedAt {
                    return a.item.updatedAt > b.item.updatedAt
                }
                return a.id < b.id
            }
        }
        return TeamInbox(team: team, entries: grouped)
    }
    return InboxSnapshot(forYou: personal, teams: teamInboxes)
}

public func needsSummary(_ entry: InboxEntry, cached: CachedSummary?) -> Bool {
    guard entry.classification.tier == .needsInput else { return false }
    guard let cached else { return true }
    let current = ChangeBaseline(item: entry.item, latestAsk: entry.classification.latestAsk?.at)
    if isSubstantialChange(from: cached.baseline, to: current) { return true }
    if cached.ask != nil && cached.schemaVersion < 2 { return true }
    return cached.ask == nil && cached.failures < 3
}

public let noAskText = "No explicit ask detected; summarize what the item is about"

/// One summary to run. `input.diff` is nil; callers fetch the diff (network) before enqueueing.
public struct SummaryJob {
    public var id: String
    public var input: SummaryInput
    public var baseline: ChangeBaseline
    public var previousFailures: Int

    public init(id: String, input: SummaryInput, baseline: ChangeBaseline, previousFailures: Int) {
        self.id = id
        self.input = input
        self.baseline = baseline
        self.previousFailures = previousFailures
    }
}

/// The job to (re)summarize one item, or nil when a current v2 summary exists and `!force`.
/// Failures carry over unless the item changed substantially since the cached attempt.
public func summaryJob(
    for item: InboxItem, classification: Classification?, handle: String, state: UserState,
    force: Bool
) -> SummaryJob? {
    let ask = classification?.latestAsk ?? Ask(at: item.createdAt, text: noAskText)
    let baseline = ChangeBaseline(item: item, latestAsk: ask.at)
    var failures = 0
    if let cached = state.summaries[item.id], !isSubstantialChange(from: cached.baseline, to: baseline) {
        if !force {
            let wanted = cached.ask == nil ? cached.failures < 3 : cached.schemaVersion < 2
            if !wanted { return nil }
        }
        failures = force ? 0 : cached.failures
    }
    return SummaryJob(
        id: item.id, input: SummaryInput(item: item, ask: ask, handle: handle, diff: nil),
        baseline: baseline, previousFailures: failures)
}

/// Needs-input entries whose cached summary is missing, outdated or retryable, in panel order.
public func summaryJobs(_ snapshot: InboxSnapshot, state: UserState) -> [SummaryJob] {
    snapshot.teams.flatMap { team in
        (team.entries[.needsInput] ?? []).compactMap { entry in
            summaryJob(
                for: entry.item, classification: entry.classification, handle: team.team.handle,
                state: state, force: false)
        }
    }
}
