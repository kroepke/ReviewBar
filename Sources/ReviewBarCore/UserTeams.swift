import Foundation

// MARK: - The user's GitHub teams (for the Settings team picker)

/// `GET /user/teams` page → "org/slug" names, sorted case-insensitively.
public func parseUserTeams(_ data: Data) throws -> [String] {
    struct Team: Decodable {
        struct Org: Decodable { let login: String }
        let slug: String
        let organization: Org
    }
    return try JSONDecoder().decode([Team].self, from: data)
        .map { "\($0.organization.login)/\($0.slug)" }
        .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
}

/// The `rel="next"` URL of a GitHub `Link` header, only when it stays on https://api.github.com.
public func nextPageURL(_ linkHeader: String?) -> URL? {
    guard let linkHeader else { return nil }
    for part in linkHeader.split(separator: ",") {
        let pieces = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard pieces.count >= 2, pieces.dropFirst().contains(#"rel="next""#),
              pieces[0].hasPrefix("<"), pieces[0].hasSuffix(">") else { continue }
        let raw = String(pieces[0].dropFirst().dropLast())
        guard let url = URL(string: raw), url.scheme == "https", url.host == "api.github.com" else { return nil }
        return url
    }
    return nil
}

public enum TeamsLoadError: Error, Equatable {
    case notLoggedIn, missingScope, other(String)

    public var message: String {
        switch self {
        case .notLoggedIn: return "Run gh auth login in Terminal, then press Refresh"
        case .missingScope: return "Your GitHub token needs the read:org scope (gh auth refresh -s read:org)"
        case .other(let text): return text
        }
    }
}

public func classifyTeamsError(_ error: Error) -> TeamsLoadError {
    switch error {
    case GitHubError.noToken: return .notLoggedIn
    case GitHubError.http(let code, _) where code == 403 || code == 404: return .missingScope
    default: return .other(error.localizedDescription)
    }
}

public struct TeamRow: Identifiable, Hashable {
    public let id: String  // "org/slug"
    public let org: String
    public let slug: String
    public let isWatched: Bool
    public let isMember: Bool

    public init(id: String, org: String, slug: String, isWatched: Bool, isMember: Bool) {
        self.id = id; self.org = org; self.slug = slug; self.isWatched = isWatched; self.isMember = isMember
    }
}

/// Rows for the Teams page, keyed by organization: every available team plus any watched team the
/// user isn't (or is no longer) a member of. Matching is case-insensitive and keeps GitHub's spelling.
/// Until the user's team list has loaded (`membershipKnown == false`), nobody is flagged "not a member".
public func teamRows(
    available: [String], watched: [String], filter: String, membershipKnown: Bool = true
) -> [String: [TeamRow]] {
    let watchedKeys = Set(watched.map { $0.lowercased() })
    let availableKeys = Set(available.map { $0.lowercased() })
    var names = available
    names += watched.filter { !availableKeys.contains($0.lowercased()) }

    let needle = filter.trimmingCharacters(in: .whitespaces).lowercased()
    var rows: [String: [TeamRow]] = [:]
    for name in names {
        let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { continue }
        let (org, slug) = (parts[0], parts[1])
        if !needle.isEmpty, !org.lowercased().contains(needle), !slug.lowercased().contains(needle) { continue }
        rows[org, default: []].append(TeamRow(
            id: name, org: org, slug: slug,
            isWatched: watchedKeys.contains(name.lowercased()),
            isMember: !membershipKnown || availableKeys.contains(name.lowercased())))
    }
    for org in rows.keys {
        rows[org]?.sort { $0.slug.localizedCaseInsensitiveCompare($1.slug) == .orderedAscending }
    }
    return rows
}

extension GitHubAPI {
    /// All teams the signed-in user belongs to, as "org/slug" (up to 10 pages of 100).
    public func userTeams() async throws -> [String] {
        var url: URL? = URL(string: "https://api.github.com/user/teams?per_page=100")
        var teams: [String] = []
        var pages = 0
        while let next = url, pages < 10 {
            let (data, link) = try await getPage(next)
            teams += try parseUserTeams(data)
            url = nextPageURL(link)
            pages += 1
        }
        return teams.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
