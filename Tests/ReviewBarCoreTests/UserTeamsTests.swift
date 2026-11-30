import Foundation
import Testing
@testable import ReviewBarCore

@Suite struct UserTeamsTests {
    @Test func parsesUserTeams() throws {
        let data = Data(#"""
        [{"slug":"core","organization":{"login":"resurfaceio"}},
         {"slug":"architecture","organization":{"login":"Graylog2"}}]
        """#.utf8)
        #expect(try parseUserTeams(data) == ["Graylog2/architecture", "resurfaceio/core"])
    }

    @Test func nextPageFromLinkHeader() {
        let header = #"<https://api.github.com/user/teams?per_page=100&page=2>; rel="next", <https://api.github.com/user/teams?per_page=100&page=3>; rel="last""#
        #expect(nextPageURL(header)?.absoluteString == "https://api.github.com/user/teams?per_page=100&page=2")
        #expect(nextPageURL(nil) == nil)
        #expect(nextPageURL(#"<https://api.github.com/user/teams?page=3>; rel="last""#) == nil)
    }

    @Test func nextPageRejectsOtherHosts() {
        #expect(nextPageURL(#"<https://evil.example/user/teams?page=2>; rel="next""#) == nil)
        #expect(nextPageURL(#"<http://api.github.com/user/teams?page=2>; rel="next""#) == nil)
    }

    @Test func classifiesErrors() {
        #expect(classifyTeamsError(GitHubError.noToken) == .notLoggedIn)
        #expect(classifyTeamsError(GitHubError.http(403, "")) == .missingScope)
        #expect(classifyTeamsError(GitHubError.http(404, "")) == .missingScope)
        #expect(classifyTeamsError(GitHubError.http(500, "boom")) == .other("GitHub HTTP 500: boom"))
        #expect(TeamsLoadError.notLoggedIn.message == "Run gh auth login in Terminal, then press Refresh")
        #expect(TeamsLoadError.missingScope.message
            == "Your GitHub token needs the read:org scope (gh auth refresh -s read:org)")
    }

    @Test func rowsMarkNonMember() {
        let rows = teamRows(available: ["Graylog2/arch"], watched: ["Old/team"], filter: "")
        let old = try? #require(rows["Old"]?.first)
        #expect(old?.isMember == false)
        #expect(old?.isWatched == true)
        #expect(rows["Graylog2"]?.first == TeamRow(id: "Graylog2/arch", org: "Graylog2", slug: "arch", isWatched: false, isMember: true))
    }

    @Test func rowsCaseInsensitiveWatch() {
        let rows = teamRows(available: ["Graylog2/Architecture"], watched: ["graylog2/architecture"], filter: "")
        #expect(rows.count == 1)
        #expect(rows["Graylog2"] == [TeamRow(id: "Graylog2/Architecture", org: "Graylog2", slug: "Architecture", isWatched: true, isMember: true)])
    }

    @Test func rowsFilter() {
        let rows = teamRows(available: ["Graylog2/architecture", "Graylog2/frontend", "resurfaceio/core"], watched: [], filter: "ARCH")
        #expect(rows.keys.sorted() == ["Graylog2"])
        #expect(rows["Graylog2"]?.map(\.slug) == ["architecture"])
        let byOrg = teamRows(available: ["Graylog2/architecture", "resurfaceio/core"], watched: [], filter: "resurf")
        #expect(byOrg.keys.sorted() == ["resurfaceio"])
    }

    @Test func rowsAssumeMembershipUntilListLoaded() {
        let rows = teamRows(available: [], watched: ["Graylog2/architecture"], filter: "", membershipKnown: false)
        #expect(rows["Graylog2"]?.first?.isMember == true)
    }
}
