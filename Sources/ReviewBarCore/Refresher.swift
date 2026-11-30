import Foundation

public struct FetchResult {
    public var personal: [InboxItem]
    /// Keyed by the configured team string, "org/slug".
    public var itemsByTeam: [String: [InboxItem]]
    public var teams: [TeamContext]

    public init(personal: [InboxItem], itemsByTeam: [String: [InboxItem]], teams: [TeamContext]) {
        self.personal = personal
        self.itemsByTeam = itemsByTeam
        self.teams = teams
    }
}

public actor Refresher {
    private let api: GitHubAPIProtocol
    private let teams: [String]
    private let now: @Sendable () -> Date
    private var membersCache: [String: (members: Set<String>, fetchedAt: Date)] = [:]
    private static let membersTTL: TimeInterval = 86400

    public init(api: GitHubAPIProtocol, teams: [String], now: @escaping @Sendable () -> Date = { Date() }) {
        self.api = api
        self.teams = teams
        self.now = now
    }

    public func fetch() async throws -> FetchResult {
        let login = try await api.currentLogin()
        var itemsByTeam: [String: [InboxItem]] = [:]
        var contexts: [TeamContext] = []

        for team in teams {
            let parts = team.split(separator: "/", maxSplits: 1).map(String.init)
            let members = try await members(for: team, org: parts.first ?? "", slug: parts.count > 1 ? parts[1] : "")
            contexts.append(TeamContext(team: team, members: members))

            let review = try await api.search(
                "is:pr is:open archived:false team-review-requested:\(team)", source: .teamReview)
            let mentions = try await api.search(
                "is:open archived:false team:\(team)", source: .mention)
            itemsByTeam[team] = Self.merge(review + mentions)
        }

        let personal = try await api.search(
            "is:pr is:open draft:false archived:false user-review-requested:\(login)", source: .personal)
        return FetchResult(personal: personal, itemsByTeam: itemsByTeam, teams: contexts)
    }

    private func members(for team: String, org: String, slug: String) async throws -> Set<String> {
        if let cached = membersCache[team], now().timeIntervalSince(cached.fetchedAt) < Self.membersTTL {
            return cached.members
        }
        let fresh = try await api.teamMembers(org: org, slug: slug)
        membersCache[team] = (fresh, now())
        return fresh
    }

    /// Merge by node id: union `sources`, keep the first-seen item's other fields.
    private static func merge(_ items: [InboxItem]) -> [InboxItem] {
        var order: [String] = []
        var byID: [String: InboxItem] = [:]
        for item in items {
            if var existing = byID[item.id] {
                existing.sources.formUnion(item.sources)
                byID[item.id] = existing
            } else {
                order.append(item.id)
                byID[item.id] = item
            }
        }
        return order.compactMap { byID[$0] }
    }
}
