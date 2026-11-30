import Foundation
import Testing
@testable import ReviewBarCore

final class FakeAPI: GitHubAPIProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _queries: [String] = []
    private var _memberCalls = 0
    var results: [Source: [InboxItem]] = [:]
    var searchError: Error?

    var queries: [String] { lock.withLock { _queries } }
    var memberCalls: Int { lock.withLock { _memberCalls } }

    func currentLogin() async throws -> String { "alice" }
    func teamMembers(org: String, slug: String) async throws -> Set<String> {
        lock.withLock { _memberCalls += 1 }
        return ["alice", "bob"]
    }
    func search(_ q: String, source: Source) async throws -> [InboxItem] {
        lock.withLock { _queries.append(q) }
        if let searchError { throw searchError }
        return results[source] ?? []
    }
    func diff(owner: String, repo: String, number: Int) async throws -> String { "" }
    func allComments(nodeID: String) async throws -> [ReviewBarCore.Comment] { [] }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = day("2026-11-30")
    var now: Date { lock.withLock { date } }
    func advance(_ s: TimeInterval) { lock.withLock { date = date.addingTimeInterval(s) } }
}

@Suite struct RefresherTests {
    @Test func mergesSourcesByNodeID() async throws {
        let api = FakeAPI()
        var a = makeItem(); a.sources = [.teamReview]
        var b = makeItem(title: "other title"); b.sources = [.mention]
        api.results = [.teamReview: [a], .mention: [b]]
        let r = Refresher(api: api, teams: ["Graylog2/architecture"])
        let result = try await r.fetch()
        let items = try #require(result.itemsByTeam["Graylog2/architecture"])
        #expect(items.count == 1)
        #expect(items[0].sources == [.teamReview, .mention])
        #expect(items[0].title == "Add feature")
        #expect(result.teams.first?.members == ["alice", "bob"])
    }

    @Test func queriesAreExact() async throws {
        let api = FakeAPI()
        let r = Refresher(api: api, teams: ["Graylog2/architecture"])
        _ = try await r.fetch()
        #expect(Set(api.queries) == [
            "is:pr is:open archived:false team-review-requested:Graylog2/architecture",
            "is:open archived:false team:Graylog2/architecture",
            "is:pr is:open draft:false archived:false user-review-requested:alice",
        ])
    }

    @Test func membersCachedFor24h() async throws {
        let api = FakeAPI()
        let clock = Clock()
        let r = Refresher(api: api, teams: ["Graylog2/architecture"], now: { clock.now })
        _ = try await r.fetch()
        clock.advance(3600)
        _ = try await r.fetch()
        #expect(api.memberCalls == 1)
        clock.advance(86400)
        _ = try await r.fetch()
        #expect(api.memberCalls == 2)
    }

    @Test func errorPropagates() async {
        let api = FakeAPI()
        api.searchError = GitHubError.http(502, "bad gateway")
        let r = Refresher(api: api, teams: ["Graylog2/architecture"])
        await #expect(throws: GitHubError.self) { try await r.fetch() }
    }
}
