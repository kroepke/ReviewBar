import Foundation

public enum GraphQLQueries {
    public static let search = """
        query($q: String!, $after: String) {
          search(type: ISSUE, query: $q, first: 50, after: $after) {
            pageInfo { hasNextPage endCursor }
            nodes {
              ... on PullRequest {
                id number title url createdAt updatedAt body
                repository { name owner { login } }
                author { login __typename }
                comments(last: 50) { totalCount nodes { author { login } createdAt body } }
                isDraft additions deletions changedFiles headRefOid
                reviews(last: 50) { nodes { author { login } submittedAt body state } }
                reviewRequests(first: 20) { nodes { requestedReviewer { ... on Team { slug } } } }
                timelineItems(last: 20, itemTypes: [REVIEW_REQUESTED_EVENT]) {
                  nodes { ... on ReviewRequestedEvent { createdAt actor { login } requestedReviewer { ... on Team { slug } } } }
                }
              }
              ... on Issue {
                id number title url createdAt updatedAt body
                repository { name owner { login } }
                author { login __typename }
                comments(last: 50) { totalCount nodes { author { login } createdAt body } }
              }
            }
          }
        }
        """
}

public enum GitHubError: Error, LocalizedError {
    case noToken
    case http(Int, String)
    case graphQL(String)

    public var errorDescription: String? {
        switch self {
        case .noToken: return "No GitHub token found (set GITHUB_TOKEN or run `gh auth login`)."
        case .http(let code, let message): return "GitHub HTTP \(code): \(message)"
        case .graphQL(let message): return "GitHub GraphQL error: \(message)"
        }
    }
}

public struct SearchPage {
    public let items: [InboxItem]
    public let nextCursor: String?
    /// IDs of items whose `comments.totalCount` exceeds the 50 comments fetched.
    public let truncatedCommentIDs: [String]

    public init(items: [InboxItem], nextCursor: String?, truncatedCommentIDs: [String]) {
        self.items = items
        self.nextCursor = nextCursor
        self.truncatedCommentIDs = truncatedCommentIDs
    }
}

// MARK: - Wire format

private struct Wire: Decodable {
    struct GQLError: Decodable { let message: String }
    struct Data: Decodable { let search: Search }
    struct Search: Decodable {
        let pageInfo: PageInfo
        let nodes: [Node?]
    }
    struct PageInfo: Decodable {
        let hasNextPage: Bool
        let endCursor: String?
    }
    struct Author: Decodable {
        let login: String?
        let __typename: String?
    }
    struct Repo: Decodable {
        let name: String
        struct Owner: Decodable { let login: String }
        let owner: Owner
    }
    struct Reviewer: Decodable { let slug: String? }
    struct Node: Decodable {
        // Absent when the search hit is neither PullRequest nor Issue.
        let id: String?
        let number: Int?
        let title: String?
        let url: URL?
        let createdAt: Date?
        let updatedAt: Date?
        let body: String?
        let repository: Repo?
        let author: Author?
        let comments: Comments?
        let isDraft: Bool?
        let additions: Int?
        let deletions: Int?
        let changedFiles: Int?
        let headRefOid: String?
        let reviews: Nodes<WReview>?
        let reviewRequests: Nodes<ReviewRequest>?
        let timelineItems: Nodes<TimelineEvent>?
    }
    struct Nodes<T: Decodable>: Decodable { let nodes: [T?]? }
    struct Comments: Decodable {
        let totalCount: Int
        let nodes: [WComment?]?
    }
    struct WComment: Decodable {
        let author: Author?
        let createdAt: Date
        let body: String
    }
    struct WReview: Decodable {
        let author: Author?
        let submittedAt: Date?
        let body: String
        let state: String?
    }
    struct ReviewRequest: Decodable { let requestedReviewer: Reviewer? }
    struct TimelineEvent: Decodable {
        let createdAt: Date?
        let actor: Author?
        let requestedReviewer: Reviewer?
    }

    let data: Data?
    let errors: [GQLError]?
}

private func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
        let string = try decoder.singleValueContainer().decode(String.self)
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = plain.date(from: string) ?? fractional.date(from: string) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Bad date \(string)"))
        }
        return date
    }
    return decoder
}

private func login(_ author: Wire.Author?) -> String { author?.login ?? "ghost" }

public func parseSearch(_ data: Data, source: Source) throws -> SearchPage {
    let wire = try makeDecoder().decode(Wire.self, from: data)
    if let errors = wire.errors, !errors.isEmpty {
        throw GitHubError.graphQL(errors.map(\.message).joined(separator: "; "))
    }
    guard let search = wire.data?.search else {
        throw GitHubError.graphQL("Response contained no data")
    }

    var items: [InboxItem] = []
    var truncated: [String] = []
    for case let node? in search.nodes {
        guard let id = node.id, let number = node.number, let title = node.title,
            let url = node.url, let createdAt = node.createdAt, let updatedAt = node.updatedAt,
            let repo = node.repository
        else { continue }
        let isPR = node.isDraft != nil
        if node.isDraft == true { continue }

        let authorLogin = login(node.author)
        let isBot = node.author?.__typename == "Bot" || authorLogin.hasSuffix("[bot]")

        let comments = (node.comments?.nodes ?? []).compactMap { $0 }.map {
            Comment(author: login($0.author), createdAt: $0.createdAt, body: $0.body)
        }
        if let total = node.comments?.totalCount, total > 50 { truncated.append(id) }

        let reviews = (node.reviews?.nodes ?? []).compactMap { $0 }.compactMap { review in
            review.submittedAt.map {
                Review(
                    author: login(review.author), submittedAt: $0, body: review.body,
                    state: review.state)
            }
        }
        let events = (node.timelineItems?.nodes ?? []).compactMap { $0 }.compactMap { event in
            event.createdAt.map {
                RequestEvent(
                    createdAt: $0, teamSlug: event.requestedReviewer?.slug,
                    actor: event.actor?.login)
            }
        }
        let pending = Set(
            (node.reviewRequests?.nodes ?? []).compactMap { $0?.requestedReviewer?.slug })

        items.append(
            InboxItem(
                id: id, isPR: isPR, owner: repo.owner.login, repo: repo.name, number: number,
                title: title, url: url, author: authorLogin, authorIsBot: isBot,
                createdAt: createdAt, updatedAt: updatedAt, body: node.body ?? "",
                additions: node.additions ?? 0, deletions: node.deletions ?? 0,
                changedFiles: node.changedFiles ?? 0,
                headOid: node.headRefOid, comments: comments, reviews: reviews,
                requestEvents: events, pendingTeamSlugs: pending, sources: [source]))
    }
    let cursor = search.pageInfo.hasNextPage ? search.pageInfo.endCursor : nil
    return SearchPage(items: items, nextCursor: cursor, truncatedCommentIDs: truncated)
}

// MARK: - Comments page (node(id:) query)

private struct CommentsWire: Decodable {
    struct GQLError: Decodable { let message: String }
    struct Author: Decodable { let login: String? }
    struct WComment: Decodable {
        let author: Author?
        let createdAt: Date
        let body: String
    }
    struct PageInfo: Decodable {
        let hasNextPage: Bool
        let endCursor: String?
    }
    struct Comments: Decodable {
        let pageInfo: PageInfo
        let nodes: [WComment?]
    }
    struct Node: Decodable { let comments: Comments? }
    struct Data: Decodable { let node: Node? }
    let data: Data?
    let errors: [GQLError]?
}

public func parseComments(_ data: Data) throws -> (comments: [Comment], nextCursor: String?) {
    let wire = try makeDecoder().decode(CommentsWire.self, from: data)
    if let errors = wire.errors, !errors.isEmpty {
        throw GitHubError.graphQL(errors.map(\.message).joined(separator: "; "))
    }
    guard let comments = wire.data?.node?.comments else { return ([], nil) }
    let parsed = comments.nodes.compactMap { $0 }.map {
        Comment(author: $0.author?.login ?? "ghost", createdAt: $0.createdAt, body: $0.body)
    }
    let next = comments.pageInfo.hasNextPage ? comments.pageInfo.endCursor : nil
    return (parsed, next)
}
