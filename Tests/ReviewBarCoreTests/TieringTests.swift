import Foundation
import Testing
@testable import ReviewBarCore

func day(_ s: String) -> Date {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withFullDate]
    f.timeZone = TimeZone(identifier: "UTC")!
    return f.date(from: s)!
}

func makeItem(
    author: String = "outsider", authorIsBot: Bool = false, title: String = "Add feature",
    createdAt: Date = day("2026-10-01"), updatedAt: Date = day("2026-11-29"),
    body: String = "body", additions: Int = 60, deletions: Int = 40,
    comments: [ReviewBarCore.Comment] = [], reviews: [Review] = [], requestEvents: [RequestEvent] = [],
    pending: Set<String> = []
) -> InboxItem {
    InboxItem(
        id: "I_1", isPR: true, owner: "Graylog2", repo: "graylog2-server", number: 1,
        title: title, url: URL(string: "https://github.com/Graylog2/graylog2-server/pull/1")!,
        author: author, authorIsBot: authorIsBot, createdAt: createdAt, updatedAt: updatedAt,
        body: body, additions: additions, deletions: deletions, headOid: nil,
        comments: comments, reviews: reviews, requestEvents: requestEvents,
        pendingTeamSlugs: pending, sources: [.teamReview])
}

private let team = TeamContext(
    team: "Graylog2/architecture", members: ["bob", "alice", "carol", "dave"])
private let now = day("2026-11-30")

@Suite struct TieringTests {
    @Test func requestWithoutTeamReplyNeedsInput() {
        let item = makeItem(
            requestEvents: [RequestEvent(createdAt: day("2026-10-19"), teamSlug: "architecture")],
            pending: ["architecture"])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .needsInput)
        #expect(c.reason == "no team reply since ask 2026-10-19")
        #expect(c.latestAsk?.text == "Review requested from @Graylog2/architecture")
    }

    @Test func teammateReviewAfterRequestIsCovered() {
        let item = makeItem(
            reviews: [Review(author: "bob", submittedAt: day("2026-11-30"), body: "")],
            requestEvents: [RequestEvent(createdAt: day("2026-11-13"), teamSlug: "architecture")],
            pending: ["architecture"])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .teammateHasIt)
        #expect(c.reason.contains("bob"))
        #expect(c.reason == "bob replied 2026-11-30 after ask 2026-11-13")
        #expect(c.teammateLogin == "bob")
        #expect(c.teammateReplyAt == day("2026-11-30"))
    }

    @Test func reRequestAfterTeammateReviewNeedsInput() {
        let item = makeItem(
            reviews: [Review(author: "bob", submittedAt: day("2026-11-20"), body: "lgtm")],
            requestEvents: [
                RequestEvent(createdAt: day("2026-11-13"), teamSlug: "architecture"),
                RequestEvent(createdAt: day("2026-11-30"), teamSlug: "architecture"),
            ],
            pending: ["architecture"])
        #expect(classify(item, team: team, done: nil, snoozed: nil, now: now).tier == .needsInput)
    }

    @Test func unnamedEventCountsWhileTeamPending() {
        let item = makeItem(
            requestEvents: [RequestEvent(createdAt: day("2026-11-05"), teamSlug: nil)],
            pending: ["architecture"])
        #expect(latestAsk(for: item, team: team)?.at == day("2026-11-05"))
        let notPending = makeItem(
            requestEvents: [RequestEvent(createdAt: day("2026-11-05"), teamSlug: nil)])
        #expect(latestAsk(for: notPending, team: team) == nil)
    }

    @Test func otherTeamEventIsIgnored() {
        let item = makeItem(
            requestEvents: [RequestEvent(createdAt: day("2026-11-25"), teamSlug: "other")],
            pending: ["architecture"])
        #expect(latestAsk(for: item, team: team)?.at == day("2026-10-01"))
    }

    @Test func pendingWithoutEventsUsesCreatedAt() {
        let item = makeItem(createdAt: day("2026-11-02"), pending: ["architecture"])
        #expect(latestAsk(for: item, team: team)?.at == day("2026-11-02"))
    }

    @Test func mentionByTeamMemberIsNotAnAsk() {
        let item = makeItem(
            comments: [Comment(author: "carol", createdAt: day("2026-11-20"), body: "cc @Graylog2/architecture")])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .notAPing)
        #expect(c.reason == "no ask found")
    }

    @Test func mentionInReviewBodyIsAnAsk() {
        let item = makeItem(
            reviews: [Review(author: "outsider2", submittedAt: day("2026-11-20"), body: "please look @graylog2/Architecture")])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .needsInput)
        #expect(c.latestAsk?.at == day("2026-11-20"))
        #expect(c.latestAsk?.text == "please look @graylog2/Architecture")
    }

    @Test func mentionInBodyUsesCreatedAt() {
        let item = makeItem(createdAt: day("2026-11-10"), body: "@Graylog2/architecture thoughts?")
        #expect(latestAsk(for: item, team: team)?.at == day("2026-11-10"))
    }

    @Test func lookAlikeMentionIsNotAnAsk() {
        let item = makeItem(body: "@Graylog2/architecture-leads and Graylog2/architecture")
        #expect(latestAsk(for: item, team: team) == nil)
    }

    @Test func teamMemberAuthorIsNotAPing() {
        let item = makeItem(
            author: "alice", requestEvents: [RequestEvent(createdAt: day("2026-11-13"), teamSlug: "architecture")],
            pending: ["architecture"])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .notAPing)
        #expect(c.reason == "author alice is on the team")
    }

    @Test func dependencyBumpIsNotAPing() {
        let item = makeItem(
            authorIsBot: true,
            requestEvents: [RequestEvent(createdAt: day("2026-11-13"), teamSlug: "architecture")],
            pending: ["architecture"])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .notAPing)
        #expect(c.reason == "dependency bump")
    }

    @Test func oldUnansweredMentionIsStale() {
        let item = makeItem(
            updatedAt: day("2026-09-01"),
            comments: [Comment(author: "x", createdAt: day("2026-08-30"), body: "@Graylog2/architecture ?")])
        let c = classify(item, team: team, done: nil, snoozed: nil, now: now)
        #expect(c.tier == .stale)
        #expect(c.reason == "no activity since 2026-09-01")
    }

    @Test func oldCoveredItemIsStaleToo() {
        let item = makeItem(
            updatedAt: day("2026-08-01"),
            reviews: [Review(author: "bob", submittedAt: day("2026-08-01"), body: "ok")],
            requestEvents: [RequestEvent(createdAt: day("2026-07-20"), teamSlug: "architecture")],
            pending: ["architecture"])
        #expect(classify(item, team: team, done: nil, snoozed: nil, now: now).tier == .stale)
    }

    @Test func doneStaysDoneUntilNewAsk() {
        let b = ChangeBaseline(item: makeItem(), latestAsk: day("2026-11-10"))
        let mark = Mark(at: day("2026-11-20"), until: nil, baseline: b)
        let item = makeItem(
            comments: [Comment(author: "x", createdAt: day("2026-11-10"), body: "@Graylog2/architecture")])
        let c = classify(item, team: team, done: mark, snoozed: nil, now: now)
        #expect(c.tier == .done)
        #expect(c.reason == "marked done 2026-11-20")

        let reasked = makeItem(
            comments: [
                ReviewBarCore.Comment(author: "x", createdAt: day("2026-11-10"), body: "@Graylog2/architecture"),
                ReviewBarCore.Comment(author: "x", createdAt: day("2026-11-25"), body: "again @Graylog2/architecture"),
            ])
        #expect(classify(reasked, team: team, done: mark, snoozed: nil, now: now).tier == .needsInput)
    }

    @Test func doneReRaisedBySubstantialChange() {
        let small = makeItem(additions: 60, deletions: 40, comments: [
            ReviewBarCore.Comment(author: "x", createdAt: day("2026-11-10"), body: "@Graylog2/architecture")])
        let mark = Mark(
            at: day("2026-11-20"), until: nil,
            baseline: ChangeBaseline(item: small, latestAsk: day("2026-11-10")))
        #expect(classify(small, team: team, done: mark, snoozed: nil, now: now).tier == .done)
        let big = makeItem(additions: 150, deletions: 50, comments: small.comments)
        #expect(classify(big, team: team, done: mark, snoozed: nil, now: now).tier == .needsInput)
    }

    @Test func snoozeHoldsThenExpires() {
        let item = makeItem(
            comments: [Comment(author: "x", createdAt: day("2026-11-10"), body: "@Graylog2/architecture")])
        let b = ChangeBaseline(item: item, latestAsk: day("2026-11-10"))
        let active = Mark(at: day("2026-11-20"), until: day("2026-12-05"), baseline: b)
        let c = classify(item, team: team, done: nil, snoozed: active, now: now)
        #expect(c.tier == .snoozed)
        #expect(c.reason == "snoozed until 2026-12-05")
        let expired = Mark(at: day("2026-11-20"), until: day("2026-11-29"), baseline: b)
        #expect(classify(item, team: team, done: nil, snoozed: expired, now: now).tier == .needsInput)
    }

    private func changedFixture(extra: [ReviewBarCore.Comment] = []) -> (InboxItem, ChangeBaseline) {
        let comments = [
            ReviewBarCore.Comment(author: "x", createdAt: day("2026-11-10"), body: "@Graylog2/architecture"),
            ReviewBarCore.Comment(author: "bob", createdAt: day("2026-11-12"), body: "looks fine"),
        ] + extra
        let old = makeItem(additions: 60, deletions: 40, comments: comments)
        let item = makeItem(additions: 200, deletions: 100, comments: comments)
        return (item, ChangeBaseline(item: old, latestAsk: day("2026-11-10")))
    }

    @Test func doneReRaisedByChangeIgnoresEarlierTeammateReply() {
        let (item, base) = changedFixture()
        let mark = Mark(at: day("2026-11-20"), until: nil, baseline: base)
        let c = classify(item, team: team, done: mark, snoozed: nil, now: now)
        #expect(c.tier == .needsInput)
        #expect(c.reason == "changed since marked done 2026-11-20")
    }

    @Test func doneReRaisedByChangeCoveredByLaterReply() {
        let (item, base) = changedFixture(extra: [
            ReviewBarCore.Comment(author: "bob", createdAt: day("2026-11-26"), body: "re-checked")])
        let mark = Mark(at: day("2026-11-20"), until: nil, baseline: base)
        let c = classify(item, team: team, done: mark, snoozed: nil, now: now)
        #expect(c.tier == .teammateHasIt)
        #expect(c.teammateReplyAt == day("2026-11-26"))
    }

    @Test func snoozeReRaisedByChangeIgnoresEarlierTeammateReply() {
        let (item, base) = changedFixture()
        let mark = Mark(at: day("2026-11-20"), until: day("2026-12-10"), baseline: base)
        let c = classify(item, team: team, done: nil, snoozed: mark, now: now)
        #expect(c.tier == .needsInput)
        #expect(c.reason == "changed since marked snoozed 2026-11-20")
    }
}
