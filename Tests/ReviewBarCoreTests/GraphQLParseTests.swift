import Foundation
import Testing
@testable import ReviewBarCore

@Test func parsesTeamSearchFixture() throws {
    let page = try parseSearch(fixture("search-team"), source: .teamReview)
    #expect(page.items.count == 2)  // draft dropped
    let pr = try #require(page.items.first { !$0.reviews.isEmpty })
    #expect(pr.sources == [.teamReview])
    #expect(pr.size == pr.additions + pr.deletions)
    #expect(pr.size > 0)
    #expect(pr.pendingTeamSlugs.contains("architecture"))
    #expect(pr.isPR)
    #expect(pr.owner == "Graylog2")
    #expect(pr.headOid != nil)
    #expect(pr.changedFiles == 0)  // fixture predates the changedFiles field
    #expect(!pr.authorIsBot)
    #expect(pr.createdAt < pr.updatedAt)
    #expect(page.nextCursor == "Y3Vyc29yOjM=")
    #expect(page.truncatedCommentIDs.isEmpty)
}

@Test func parsesChangedFiles() throws {
    let json = #"""
    {"data":{"search":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[
      {"id":"P1","number":7,"title":"T","url":"https://github.com/o/r/pull/7",
       "createdAt":"2026-11-01T00:00:00Z","updatedAt":"2026-11-02T00:00:00Z","body":"b",
       "repository":{"name":"r","owner":{"login":"o"}},
       "author":{"login":"alice","__typename":"User"},
       "isDraft":false,"additions":10,"deletions":2,"changedFiles":64,"headRefOid":"abc",
       "comments":{"totalCount":0,"nodes":[]},"reviews":{"nodes":[]},"reviewRequests":{"nodes":[]}}
    ]}}}
    """#.data(using: .utf8)!
    let page = try parseSearch(json, source: .teamReview)
    #expect(page.items.first?.changedFiles == 64)
}

@Test func unnamedRequestEventHasNilSlug() throws {
    let page = try parseSearch(fixture("search-team"), source: .teamReview)
    let pr = try #require(page.items.first { !$0.reviews.isEmpty })
    #expect(pr.requestEvents.contains { $0.teamSlug == nil })
    #expect(pr.requestEvents.contains { $0.teamSlug == "architecture" })
    let last = try #require(pr.requestEvents.last)
    #expect(last.createdAt == ISO8601DateFormatter().date(from: "2026-11-30T08:52:00Z"))
}

@Test func graphQLErrorsThrow() {
    let data = #"{"errors":[{"message":"rate limited"}]}"#.data(using: .utf8)!
    #expect(throws: GitHubError.self) { try parseSearch(data, source: .mention) }
}

@Test func parsesIssueBotGhostAndTruncation() throws {
    let json = #"""
    {"data":{"search":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[
      {"id":"I1","number":5,"title":"Bump x","url":"https://github.com/o/r/issues/5",
       "createdAt":"2026-11-01T00:00:00Z","updatedAt":"2026-11-02T00:00:00Z","body":"b",
       "repository":{"name":"r","owner":{"login":"o"}},
       "author":{"login":"renovate[bot]","__typename":"User"},
       "comments":{"totalCount":51,"nodes":[{"author":null,"createdAt":"2026-11-02T00:00:00Z","body":"hi"}]}},
      {}
    ]}}}
    """#.data(using: .utf8)!
    let page = try parseSearch(json, source: .mention)
    #expect(page.items.count == 1)  // empty node (unsupported type) skipped
    let i = page.items[0]
    #expect(!i.isPR)
    #expect(i.authorIsBot)
    #expect(i.comments.first?.author == "ghost")
    #expect(page.truncatedCommentIDs == ["I1"])
    #expect(page.nextCursor == nil)
}

@Suite struct ParseCommentsTests {
    @Test func parsesCommentsGhostAndCursor() throws {
        let json = """
        {"data":{"node":{"comments":{"pageInfo":{"hasNextPage":true,"endCursor":"c1"},"nodes":[
          {"author":{"login":"a"},"createdAt":"2026-11-01T10:00:00Z","body":"x"},
          {"author":null,"createdAt":"2026-11-02T10:00:00Z","body":"y"}]}}}}
        """
        let page = try parseComments(Data(json.utf8))
        #expect(page.comments.map(\.author) == ["a", "ghost"])
        #expect(page.nextCursor == "c1")
    }
}
