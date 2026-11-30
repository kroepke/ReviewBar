import Foundation

public protocol GitHubAPIProtocol: Sendable {
    func currentLogin() async throws -> String
    func teamMembers(org: String, slug: String) async throws -> Set<String>
    func search(_ q: String, source: Source) async throws -> [InboxItem]
    func diff(owner: String, repo: String, number: Int) async throws -> String
    func allComments(nodeID: String) async throws -> [Comment]
}

/// GitHub client. Auth comes from $GITHUB_TOKEN or `gh auth token`.
public actor GitHubAPI: GitHubAPIProtocol {
    private var token: String?
    private var login: String?
    private static let maxPages = 10
    /// Single session for every request: ephemeral, so nothing (PR diffs, file contents) is cached on disk.
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public init() {}

    // GUI apps don't inherit your shell PATH, so look for gh in the usual places.
    private static let ghCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    public static func ghExecutable() -> URL? {
        ghCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            .map { URL(fileURLWithPath: $0) }
    }

    private func resolveToken() throws -> String {
        if let token { return token }
        if let env = ProcessInfo.processInfo.environment["GITHUB_TOKEN"], !env.isEmpty {
            token = env
            return env
        }
        for path in Self.ghCandidates where FileManager.default.isExecutableFile(atPath: path) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: path)
            proc.arguments = ["auth", "token", "--hostname", "github.com"]
            let out = Pipe()
            proc.standardOutput = out
            proc.standardError = Pipe()
            try proc.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let value = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if proc.terminationStatus == 0, !value.isEmpty {
                token = value
                return value
            }
        }
        throw GitHubError.noToken
    }

    // MARK: - Transport

    private func send(_ req: URLRequest) async throws -> Data {
        try await sendWithResponse(req).0
    }

    private func sendWithResponse(_ req: URLRequest) async throws -> (Data, HTTPURLResponse?) {
        var req = req
        req.setValue("Bearer \(try resolveToken())", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 20
        let (data, resp) = try await session.data(for: req)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        guard code == 200 else {
            if code == 401 { token = nil } // token rotated/revoked: re-read next time
            throw GitHubError.http(code, String(decoding: data.prefix(200), as: UTF8.self))
        }
        return (data, http)
    }

    /// GET one page of a paginated REST endpoint; returns the body and its `Link` header.
    /// Only https://api.github.com URLs are accepted.
    func getPage(_ url: URL) async throws -> (Data, String?) {
        guard url.scheme == "https", url.host == "api.github.com" else { throw ReadError.invalidArguments }
        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let (data, http) = try await sendWithResponse(req)
        return (data, http?.value(forHTTPHeaderField: "Link"))
    }

    private func rest(_ path: String, query: [URLQueryItem] = [], accept: String = "application/vnd.github+json")
        async throws -> Data
    {
        guard var comps = URLComponents(string: "https://api.github.com" + path) else {
            throw ReadError.invalidArguments
        }
        if !query.isEmpty { comps.queryItems = query }
        guard let url = comps.url else { throw ReadError.invalidArguments }
        var req = URLRequest(url: url)
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return try await send(req)
    }

    private func graphQL(query: String, variables: [String: Any]) async throws -> Data {
        var req = URLRequest(url: URL(string: "https://api.github.com/graphql")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        return try await send(req)
    }

    // MARK: - API

    public func currentLogin() async throws -> String {
        if let login { return login }
        struct User: Decodable { let login: String }
        let user = try JSONDecoder().decode(User.self, from: try await rest("/user"))
        login = user.login
        return user.login
    }

    public func teamMembers(org: String, slug: String) async throws -> Set<String> {
        struct Member: Decodable { let login: String }
        let data = try await rest(
            "/orgs/\(org)/teams/\(slug)/members", query: [URLQueryItem(name: "per_page", value: "100")])
        return Set(try JSONDecoder().decode([Member].self, from: data).map(\.login))
    }

    public func search(_ q: String, source: Source) async throws -> [InboxItem] {
        var items: [InboxItem] = []
        var cursor: String?
        for _ in 0..<Self.maxPages {
            let data = try await graphQL(
                query: GraphQLQueries.search,
                variables: ["q": q, "after": cursor as Any? ?? NSNull()])
            let page = try parseSearch(data, source: source)
            var pageItems = page.items
            for id in page.truncatedCommentIDs {
                if let idx = pageItems.firstIndex(where: { $0.id == id }) {
                    pageItems[idx].comments = try await allComments(nodeID: id)
                }
            }
            items += pageItems
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return items
    }

    public func diff(owner: String, repo: String, number: Int) async throws -> String {
        let data = try await rest(
            "/repos/\(owner)/\(repo)/pulls/\(number)", accept: "application/vnd.github.diff")
        return String(decoding: data, as: UTF8.self)
    }

    /// Read-only: a single GET of the contents endpoint (file text, or one line per directory entry).
    public func contents(owner: String, repo: String, path: String, ref: String?) async throws -> String {
        guard let requestPath = contentsRequestPath(owner: owner, repo: repo, path: path),
            ref.map(validRef) ?? true
        else { throw ReadError.invalidArguments }
        let query = ref.map { [URLQueryItem(name: "ref", value: $0)] } ?? []
        return try formatContents(try await rest(requestPath, query: query))
    }

    // MARK: - Read-only lookups for Ask Claude (GET only, fixed host)

    private func checkTarget(owner: String, repo: String, number: Int) throws {
        guard validRepo(owner: owner, repo: repo), parseNumber(String(number)) != nil else {
            throw ReadError.invalidArguments
        }
    }

    /// PR metadata, body and the first page (100) of changed files.
    public func pullSummary(owner: String, repo: String, number: Int) async throws -> String {
        try checkTarget(owner: owner, repo: repo, number: number)
        let base = "/repos/\(owner)/\(repo)/pulls/\(number)"
        let pr = try await rest(base)
        let files = try await rest(base + "/files", query: [URLQueryItem(name: "per_page", value: "100")])
        return try formatPull(pr, files: files)
    }

    public func pullDiff(owner: String, repo: String, number: Int) async throws -> String {
        try checkTarget(owner: owner, repo: repo, number: number)
        return truncateOutput(try await diff(owner: owner, repo: repo, number: number))
    }

    /// Issue (or PR conversation) with its first 50 comments.
    public func issueSummary(owner: String, repo: String, number: Int) async throws -> String {
        try checkTarget(owner: owner, repo: repo, number: number)
        let base = "/repos/\(owner)/\(repo)/issues/\(number)"
        let issue = try await rest(base)
        let comments = try await rest(base + "/comments", query: [URLQueryItem(name: "per_page", value: "50")])
        return try formatIssue(issue, comments: comments)
    }

    public func searchSummary(_ query: String, kind: SearchKind) async throws -> String {
        guard validSearchQuery(query) else { throw ReadError.invalidArguments }
        let path = kind == .issues ? "/search/issues" : "/search/code"
        let data = try await rest(
            path,
            query: [
                URLQueryItem(name: "q", value: query),
                URLQueryItem(name: "per_page", value: String(searchResultLimit)),
            ])
        return try formatSearch(data, kind: kind)
    }

    private static let commentsQuery = """
        query($id: ID!, $after: String) {
          node(id: $id) {
            ... on Issue {
              comments(first: 100, after: $after) {
                pageInfo { hasNextPage endCursor }
                nodes { author { login } createdAt body }
              }
            }
            ... on PullRequest {
              comments(first: 100, after: $after) {
                pageInfo { hasNextPage endCursor }
                nodes { author { login } createdAt body }
              }
            }
          }
        }
        """

    public func allComments(nodeID: String) async throws -> [Comment] {
        var all: [Comment] = []
        var cursor: String?
        for _ in 0..<Self.maxPages {
            let data = try await graphQL(
                query: Self.commentsQuery,
                variables: ["id": nodeID, "after": cursor as Any? ?? NSNull()])
            let page = try parseComments(data)
            all += page.comments
            guard let next = page.nextCursor else { break }
            cursor = next
        }
        return all.sorted { $0.createdAt < $1.createdAt }
    }
}
