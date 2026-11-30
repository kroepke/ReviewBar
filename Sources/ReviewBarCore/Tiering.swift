import Foundation

public struct TeamContext {
    public var org: String
    public var slug: String
    public var members: Set<String>

    public var handle: String { "@\(org)/\(slug)" }

    /// `team` is "Graylog2/architecture".
    public init(team: String, members: Set<String>) {
        let parts = team.split(separator: "/", maxSplits: 1).map(String.init)
        self.org = parts.first ?? ""
        self.slug = parts.count > 1 ? parts[1] : ""
        self.members = members
    }
}

public enum Tier: String, Codable, CaseIterable {
    case needsInput, teammateHasIt, stale, notAPing, snoozed, done
}

public struct Ask: Hashable {
    public var at: Date
    /// The mention's body, or "Review requested from @org/slug".
    public var text: String

    public init(at: Date, text: String) {
        self.at = at
        self.text = text
    }
}

public struct Classification: Hashable {
    public var tier: Tier
    public var reason: String
    public var latestAsk: Ask?
    public var teammateLogin: String?
    public var teammateReplyAt: Date?

    public init(
        tier: Tier, reason: String, latestAsk: Ask? = nil,
        teammateLogin: String? = nil, teammateReplyAt: Date? = nil
    ) {
        self.tier = tier
        self.reason = reason
        self.latestAsk = latestAsk
        self.teammateLogin = teammateLogin
        self.teammateReplyAt = teammateReplyAt
    }
}

public func latestAsk(for item: InboxItem, team: TeamContext) -> Ask? {
    var asks: [Ask] = []

    let pending = item.pendingTeamSlugs.contains(team.slug)
    let requestDates = item.requestEvents
        .filter { $0.teamSlug == team.slug || ($0.teamSlug == nil && pending) }
        .map(\.createdAt)
    let requestText = "Review requested from \(team.handle)"
    if let latest = requestDates.max() {
        asks.append(Ask(at: latest, text: requestText))
    } else if pending {
        asks.append(Ask(at: item.createdAt, text: requestText))
    }

    func consider(author: String, at: Date, body: String) {
        guard !team.members.contains(author), mentions(body, handle: team.handle) else { return }
        asks.append(Ask(at: at, text: body))
    }
    consider(author: item.author, at: item.createdAt, body: item.body)
    for c in item.comments { consider(author: c.author, at: c.createdAt, body: c.body) }
    for r in item.reviews { consider(author: r.author, at: r.submittedAt, body: r.body) }

    return asks.max { $0.at < $1.at }
}

private let staleInterval: TimeInterval = 60 * 86_400

private func formatDay(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withFullDate]
    f.timeZone = TimeZone(identifier: "UTC")
    return f.string(from: date)
}

public func classify(
    _ item: InboxItem, team: TeamContext, done: Mark?, snoozed: Mark?, now: Date
) -> Classification {
    if team.members.contains(item.author) {
        return Classification(tier: .notAPing, reason: "author \(item.author) is on the team")
    }
    if item.isDependencyBump {
        return Classification(tier: .notAPing, reason: "dependency bump")
    }
    guard let ask = latestAsk(for: item, team: team) else {
        return Classification(tier: .notAPing, reason: "no ask found")
    }

    enum MarkState { case holds, releasedByAsk, releasedByChange }
    func state(_ mark: Mark) -> MarkState {
        if ask.at > mark.at { return .releasedByAsk }
        let current = ChangeBaseline(item: item, latestAsk: ask.at)
        return isSubstantialChange(from: mark.baseline, to: current) ? .releasedByChange : .holds
    }

    // A mark released by a substantial change sends the item back to needs-input:
    // only team replies after the mark count.
    var changedMark: (mark: Mark, kind: String)?

    if let mark = done {
        switch state(mark) {
        case .holds:
            return Classification(
                tier: .done, reason: "marked done \(formatDay(mark.at))", latestAsk: ask)
        case .releasedByChange: changedMark = (mark, "done")
        case .releasedByAsk: break
        }
    }
    if let mark = snoozed, let until = mark.until, until > now {
        switch state(mark) {
        case .holds:
            return Classification(
                tier: .snoozed, reason: "snoozed until \(formatDay(until))", latestAsk: ask)
        case .releasedByChange: if changedMark == nil { changedMark = (mark, "snoozed") }
        case .releasedByAsk: break
        }
    }

    let replyFloor = max(ask.at, changedMark?.mark.at ?? ask.at)
    var replies: [(login: String, at: Date)] = []
    for c in item.comments where team.members.contains(c.author) && c.createdAt > replyFloor {
        replies.append((c.author, c.createdAt))
    }
    for r in item.reviews where team.members.contains(r.author) && r.submittedAt > replyFloor {
        replies.append((r.author, r.submittedAt))
    }
    let reply = replies.max { $0.at < $1.at }

    var result: Classification
    if let reply {
        result = Classification(
            tier: .teammateHasIt,
            reason: "\(reply.login) replied \(formatDay(reply.at)) after ask \(formatDay(ask.at))",
            latestAsk: ask, teammateLogin: reply.login, teammateReplyAt: reply.at)
    } else if let changed = changedMark {
        result = Classification(
            tier: .needsInput,
            reason: "changed since marked \(changed.kind) \(formatDay(changed.mark.at))",
            latestAsk: ask)
    } else {
        result = Classification(
            tier: .needsInput, reason: "no team reply since ask \(formatDay(ask.at))", latestAsk: ask)
    }

    if now.timeIntervalSince(item.updatedAt) > staleInterval {
        result.tier = .stale
        result.reason = "no activity since \(formatDay(item.updatedAt))"
    }
    return result
}
