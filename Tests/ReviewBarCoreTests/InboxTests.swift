import Foundation
import Testing
@testable import ReviewBarCore

private let team = TeamContext(team: "Graylog2/architecture", members: ["bob", "carol"])
private let now = day("2026-11-30")

private func asked(
    _ id: String, ask: String, title: String = "Add feature", number: Int = 1,
    updatedAt: Date = day("2026-11-29"), additions: Int = 60, deletions: Int = 40,
    comments: [ReviewBarCore.Comment] = []
) -> InboxItem {
    var item = makeItem(
        title: title, updatedAt: updatedAt, additions: additions, deletions: deletions,
        comments: comments,
        requestEvents: [RequestEvent(createdAt: day(ask), teamSlug: "architecture")],
        pending: ["architecture"])
    item.id = id
    item.number = number
    return item
}

private func build(
    _ items: [InboxItem], personal: [InboxItem] = [], state: UserState = UserState()
) -> InboxSnapshot {
    buildInbox(
        itemsByTeam: ["Graylog2/architecture": items], personal: personal, teams: [team],
        state: state, now: now)
}

private func entry(_ item: InboxItem) -> InboxEntry {
    InboxEntry(
        item: item, classification: classify(item, team: team, done: nil, snoozed: nil, now: now),
        summary: nil, alsoAskedOfYou: false)
}

@Suite struct InboxTests {
    @Test func badgeCountsOnlyNeedsInput() {
        let a = asked("A", ask: "2026-11-01")
        var b = asked("B", ask: "2026-11-02")
        b.author = "bob"  // team member -> notAPing
        let snap = build([a, b])
        #expect(snap.badge == 1)
        #expect(snap.teams[0].entries[.notAPing]?.count == 1)
    }

    @Test func personalAndTeamItemAppearsInBoth() {
        let a = asked("A", ask: "2026-11-01")
        let snap = build([a], personal: [a])
        #expect(snap.forYou.map(\.id) == ["A"])
        #expect(snap.teams[0].entries[.needsInput]?.first?.alsoAskedOfYou == true)
        #expect(snap.badge == 1)
    }

    @Test func needsInputSortedOldestAskFirst() {
        let newer = asked("A", ask: "2026-11-20", updatedAt: day("2026-11-29"))
        let older = asked("B", ask: "2026-11-02", updatedAt: day("2026-11-10"))
        let snap = build([newer, older])
        #expect(snap.teams[0].entries[.needsInput]?.map(\.id) == ["B", "A"])
    }

    @Test func otherTiersSortedNewestActivityFirst() {
        func replied(_ id: String, updated: String) -> InboxItem {
            asked(id, ask: "2026-11-01", updatedAt: day(updated), comments: [
                ReviewBarCore.Comment(author: "carol", createdAt: day("2026-11-05"), body: "on it")
            ])
        }
        let snap = build([replied("A", updated: "2026-11-10"), replied("B", updated: "2026-11-20")])
        #expect(snap.teams[0].entries[.teammateHasIt]?.map(\.id) == ["B", "A"])
    }

    @Test func summaryOnlyForNeedsInput() {
        let item = asked("A", ask: "2026-11-01", comments: [
            ReviewBarCore.Comment(author: "carol", createdAt: day("2026-11-05"), body: "on it")
        ])
        let e = entry(item)
        #expect(e.classification.tier == .teammateHasIt)
        #expect(needsSummary(e, cached: nil) == false)
    }

    @Test func summaryRerunsOnSubstantialChangeOnly() {
        let item = asked("A", ask: "2026-11-01")
        let e = entry(item)
        let base = ChangeBaseline(item: item, latestAsk: e.classification.latestAsk?.at)
        let cached = CachedSummary(baseline: base, ask: "Sign-off", topic: "X", createdAt: now, failures: 0)
        #expect(needsSummary(e, cached: nil))
        #expect(needsSummary(e, cached: cached) == false)
        let grown = entry(asked("A", ask: "2026-11-01", additions: 100, deletions: 60))
        #expect(needsSummary(grown, cached: cached))
    }

    @Test func failedSummaryRetriedUpToThreeTimes() {
        let item = asked("A", ask: "2026-11-01")
        let e = entry(item)
        let base = ChangeBaseline(item: item, latestAsk: e.classification.latestAsk?.at)
        func failed(_ n: Int) -> CachedSummary {
            CachedSummary(baseline: base, ask: nil, topic: nil, createdAt: now, failures: n)
        }
        #expect(needsSummary(e, cached: failed(2)))
        #expect(needsSummary(e, cached: failed(3)) == false)
        let grown = entry(asked("A", ask: "2026-11-01", additions: 100, deletions: 60))
        #expect(needsSummary(grown, cached: failed(3)))
    }

    @Test func summaryJobsCoverNeedsInputWithoutFreshSummary() {
        let fresh = asked("A", ask: "2026-11-01")
        let missing = asked("B", ask: "2026-11-02")
        let failed = asked("C", ask: "2026-11-03")
        let replied = asked("D", ask: "2026-11-01", comments: [
            ReviewBarCore.Comment(author: "carol", createdAt: day("2026-11-05"), body: "on it")
        ])
        var state = UserState()
        state.summaries["A"] = CachedSummary(
            baseline: ChangeBaseline(item: fresh, latestAsk: day("2026-11-01")),
            ask: "Sign off", topic: "API", createdAt: now, failures: 0)
        state.summaries["C"] = CachedSummary(
            baseline: ChangeBaseline(item: failed, latestAsk: day("2026-11-03")),
            ask: nil, topic: nil, createdAt: now, failures: 2)

        let jobs = summaryJobs(build([fresh, missing, failed, replied], state: state), state: state)

        #expect(jobs.map(\.id) == ["B", "C"])
        #expect(jobs.map(\.previousFailures) == [0, 2])
        #expect(jobs[0].baseline == ChangeBaseline(item: missing, latestAsk: day("2026-11-02")))
        #expect(jobs[0].input.ask.at == day("2026-11-02"))
        #expect(jobs[0].input.handle == "@Graylog2/architecture")
        #expect(jobs[0].input.diff == nil)
    }

    @Test func summaryJobsResetFailuresAfterSubstantialChange() {
        let old = asked("A", ask: "2026-11-01")
        let grown = asked("A", ask: "2026-11-01", additions: 100, deletions: 60)
        var state = UserState()
        state.summaries["A"] = CachedSummary(
            baseline: ChangeBaseline(item: old, latestAsk: day("2026-11-01")),
            ask: nil, topic: nil, createdAt: now, failures: 3)

        let jobs = summaryJobs(build([grown], state: state), state: state)

        #expect(jobs.map(\.id) == ["A"])
        #expect(jobs.first?.previousFailures == 0)
    }

    @Test func dumpFormat() {
        let a = asked("A", ask: "2026-11-01", title: "Plugin API", number: 7)
        var b = asked("B", ask: "2026-11-02", title: "Bump", number: 8)
        b.author = "bob"
        var state = UserState()
        let base = ChangeBaseline(item: a, latestAsk: day("2026-11-01"))
        state.summaries["A"] = CachedSummary(
            baseline: base, ask: "Sign off on the API", topic: "API", createdAt: now, failures: 0)
        let snap = build([a, b], personal: [a], state: state)
        #expect(dumpLines(snap) == [
            "== For you",
            "  Graylog2/graylog2-server#7 Plugin API",
            "== @Graylog2/architecture (badge 1)",
            "[needsInput] Graylog2/graylog2-server#7 Plugin API — no team reply since ask 2026-11-01",
            "    ask: Sign off on the API",
            "[notAPing] Graylog2/graylog2-server#8 Bump — author bob is on the team",
        ])
    }
}

@Suite struct DumpNoTeamsTests {
    @Test func dumpNoTeamsLine() {
        #expect(dumpLines(InboxSnapshot(forYou: [], teams: []))
            == ["== No teams configured (open ReviewBar Settings)"])
    }

    @Test func dumpNoTeamsComesAfterForYou() {
        let item = makeItem()
        #expect(dumpLines(InboxSnapshot(forYou: [item], teams: [])) == [
            "== For you",
            "  \(item.owner)/\(item.repo)#\(item.number) \(item.title)",
            "== No teams configured (open ReviewBar Settings)",
        ])
    }
}
