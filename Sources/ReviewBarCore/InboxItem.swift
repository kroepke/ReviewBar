import Foundation

public enum Source: String, Codable, Hashable {
    case teamReview, mention, personal
}

public struct Comment: Hashable {
    public var author: String
    public var createdAt: Date
    public var body: String

    public init(author: String, createdAt: Date, body: String) {
        self.author = author
        self.createdAt = createdAt
        self.body = body
    }
}

public struct Review: Hashable {
    public var author: String
    public var submittedAt: Date
    public var body: String
    /// APPROVED, CHANGES_REQUESTED, COMMENTED, …
    public var state: String?

    public init(author: String, submittedAt: Date, body: String, state: String? = nil) {
        self.author = author
        self.submittedAt = submittedAt
        self.body = body
        self.state = state
    }
}

public struct RequestEvent: Hashable {
    public var createdAt: Date
    /// nil = GitHub didn't say which team was requested.
    public var teamSlug: String?
    /// Who requested the review.
    public var actor: String?

    public init(createdAt: Date, teamSlug: String?, actor: String? = nil) {
        self.createdAt = createdAt
        self.teamSlug = teamSlug
        self.actor = actor
    }
}

public struct InboxItem: Identifiable, Hashable {
    /// GitHub node ID.
    public var id: String
    public var isPR: Bool
    public var owner: String
    public var repo: String
    public var number: Int
    public var title: String
    public var url: URL
    public var author: String
    public var authorIsBot: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var body: String
    public var additions: Int
    public var deletions: Int
    public var changedFiles: Int
    public var headOid: String?
    public var comments: [Comment]
    public var reviews: [Review]
    public var requestEvents: [RequestEvent]
    public var pendingTeamSlugs: Set<String>
    public var sources: Set<Source>

    public init(
        id: String, isPR: Bool, owner: String, repo: String, number: Int, title: String, url: URL,
        author: String, authorIsBot: Bool, createdAt: Date, updatedAt: Date, body: String,
        additions: Int, deletions: Int, changedFiles: Int = 0, headOid: String?, comments: [Comment], reviews: [Review],
        requestEvents: [RequestEvent], pendingTeamSlugs: Set<String>, sources: Set<Source>
    ) {
        self.id = id
        self.isPR = isPR
        self.owner = owner
        self.repo = repo
        self.number = number
        self.title = title
        self.url = url
        self.author = author
        self.authorIsBot = authorIsBot
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.body = body
        self.additions = additions
        self.deletions = deletions
        self.changedFiles = changedFiles
        self.headOid = headOid
        self.comments = comments
        self.reviews = reviews
        self.requestEvents = requestEvents
        self.pendingTeamSlugs = pendingTeamSlugs
        self.sources = sources
    }

    public var size: Int { additions + deletions }

    /// Dependabot/Renovate-style PRs get collapsed into a single line in team sections.
    public var isDependencyBump: Bool {
        authorIsBot
            || title.hasPrefix("Bump ")
            || title.hasPrefix("build(deps")
            || title.hasPrefix("chore(deps")
    }
}
