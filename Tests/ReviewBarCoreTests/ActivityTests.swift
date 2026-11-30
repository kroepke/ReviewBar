import Foundation
import Testing
@testable import ReviewBarCore

@Test func parsesReviewStateAndActor() throws {
    let page = try parseSearch(fixture("search-team"), source: .teamReview)
    let pr = try #require(page.items.first { !$0.reviews.isEmpty })
    #expect(pr.reviews.first?.state == "COMMENTED")
    #expect(pr.requestEvents.contains { $0.actor == "erin" })
}

@Test func activityNewestFirstCapped() {
    let comments = (1...20).map {
        ReviewBarCore.Comment(author: "u\($0)", createdAt: day("2026-11-01").addingTimeInterval(Double($0) * 60), body: "c\($0)")
    }
    let events = activity(for: makeItem(comments: comments), members: [], teamSlug: "architecture")
    #expect(events.count == 12)
    #expect(events == events.sorted { $0.at > $1.at })
    #expect(events.first?.who == "u20")
    #expect(Set(events.map(\.id)).count == 12)
}

@Test func activityTexts() {
    let item = makeItem(
        author: "outsider", createdAt: day("2026-10-01"),
        comments: [
            ReviewBarCore.Comment(author: "outsider", createdAt: day("2026-10-03"), body: "Hey @Graylog2/architecture please look. Thanks"),
            ReviewBarCore.Comment(author: "other", createdAt: day("2026-10-04"), body: "Looks odd. Why?"),
        ],
        reviews: [
            Review(author: "a", submittedAt: day("2026-10-05"), body: "", state: "APPROVED"),
            Review(author: "b", submittedAt: day("2026-10-06"), body: "", state: "CHANGES_REQUESTED"),
            Review(author: "c", submittedAt: day("2026-10-07"), body: "Some thoughts. More.", state: "COMMENTED"),
            Review(author: "d", submittedAt: day("2026-10-08"), body: "", state: "COMMENTED"),
        ],
        requestEvents: [
            RequestEvent(createdAt: day("2026-10-02"), teamSlug: "architecture", actor: "outsider"),
            RequestEvent(createdAt: day("2026-10-02"), teamSlug: "other-team", actor: "x"),
            RequestEvent(createdAt: day("2026-10-02"), teamSlug: "architecture"),
        ],
        pending: ["architecture"])
    let texts = activity(for: item, members: [], teamSlug: "architecture").reversed().map(\.text)
    #expect(texts == [
        "opened",
        "requested review from @Graylog2/architecture",
        "requested review from @Graylog2/architecture",
        "mentioned the team: Hey @Graylog2/architecture please look.",
        "commented: Looks odd.",
        "reviewed: approved",
        "reviewed: changes requested",
        "reviewed: Some thoughts.",
        "reviewed",
    ])
    let someone = activity(for: item, members: [], teamSlug: "architecture").first { $0.who == "someone" }
    #expect(someone != nil)

    let forYou = activity(for: item, members: [], teamSlug: nil).map(\.text)
    #expect(forYou.contains("commented: Hey @Graylog2/architecture please look."))
    #expect(!forYou.contains { $0.hasPrefix("requested review") })
}

@Test func activityMarksTeamMembers() {
    let item = makeItem(comments: [ReviewBarCore.Comment(author: "bob", createdAt: day("2026-10-03"), body: "hi")])
    let events = activity(for: item, members: ["bob"], teamSlug: "architecture")
    #expect(events.first { $0.who == "bob" }?.isTeamMember == true)
    #expect(events.first { $0.who == "outsider" }?.isTeamMember == false)
}

@Test func activityIDsStableWhenCommentAdded() {
    let base = makeItem(
        comments: [ReviewBarCore.Comment(author: "x", createdAt: day("2026-10-03"), body: "a")],
        reviews: [Review(author: "r", submittedAt: day("2026-10-05"), body: "", state: "APPROVED")],
        requestEvents: [RequestEvent(createdAt: day("2026-10-02"), teamSlug: "architecture", actor: "o")])
    var more = base
    more.comments.append(ReviewBarCore.Comment(author: "y", createdAt: day("2026-10-09"), body: "b"))
    let before = activity(for: base, members: [], teamSlug: "architecture")
    let after = activity(for: more, members: [], teamSlug: "architecture")
    #expect(Set(before.map(\.id)).isSubset(of: Set(after.map(\.id))))
    #expect(after.count == before.count + 1)
}

private let nilSlugEvent = RequestEvent(createdAt: day("2026-10-02"), teamSlug: nil, actor: "o")

@Test func nilSlugEventCountsWhileTeamPending() {
    let item = makeItem(requestEvents: [nilSlugEvent], pending: ["architecture"])
    let texts = activity(for: item, members: [], teamSlug: "architecture").map(\.text)
    #expect(texts.contains("requested review from @Graylog2/architecture"))
}

@Test func nilSlugEventSkippedWhenTeamNotPending() {
    let item = makeItem(requestEvents: [nilSlugEvent], pending: [])
    let texts = activity(for: item, members: [], teamSlug: "architecture").map(\.text)
    #expect(!texts.contains { $0.hasPrefix("requested review") })
}

@Test func forYouNilSlugEventIsBareRequest() {
    let item = makeItem(requestEvents: [nilSlugEvent])
    let texts = activity(for: item, members: [], teamSlug: nil).map(\.text)
    #expect(texts.contains("requested review"))
}
