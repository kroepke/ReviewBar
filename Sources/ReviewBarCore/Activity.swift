import Foundation

public struct ActivityEvent: Hashable, Identifiable {
    public var id: String
    public var at: Date
    public var who: String
    public var isTeamMember: Bool
    public var text: String

    public init(id: String, at: Date, who: String, isTeamMember: Bool, text: String) {
        self.id = id
        self.at = at
        self.who = who
        self.isTeamMember = isTeamMember
        self.text = text
    }
}

/// Most recent events on `item` (opened, review requests for `teamSlug`, comments, reviews), newest first.
public func activity(
    for item: InboxItem, members: Set<String>, teamSlug: String?, limit: Int = 12
) -> [ActivityEvent] {
    let handle = teamSlug.map { "@\(item.owner)/\($0)" }
    var events: [ActivityEvent] = []

    func add(_ id: String, _ at: Date, _ who: String, _ text: String) {
        events.append(
            ActivityEvent(id: id, at: at, who: who, isTeamMember: members.contains(who), text: text))
    }
    func text(_ verb: String, _ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let sentence = trimmed.isEmpty ? nil : firstSentence(of: trimmed)
        guard let sentence, sentence != "No description." else { return verb }
        return "\(verb): \(sentence)"
    }

    add("opened", item.createdAt, item.author, "opened")

    for (i, event) in item.requestEvents.enumerated() {
        let who = event.actor ?? "someone"
        if let slug = event.teamSlug {
            guard slug == teamSlug else { continue }
            add("request-\(i)", event.createdAt, who, "requested review from @\(item.owner)/\(slug)")
        } else if let teamSlug {
            guard item.pendingTeamSlugs.contains(teamSlug) else { continue }
            add("request-\(i)", event.createdAt, who, "requested review from @\(item.owner)/\(teamSlug)")
        } else {
            add("request-\(i)", event.createdAt, who, "requested review")
        }
    }

    for (i, comment) in item.comments.enumerated() {
        let isMention = handle.map { mentions(comment.body, handle: $0) } ?? false
        let line = isMention && !members.contains(comment.author)
            ? text("mentioned the team", comment.body) : text("commented", comment.body)
        add("comment-\(i)", comment.createdAt, comment.author, line)
    }

    for (i, review) in item.reviews.enumerated() {
        let line: String
        switch review.state {
        case "APPROVED": line = "reviewed: approved"
        case "CHANGES_REQUESTED": line = "reviewed: changes requested"
        default: line = text("reviewed", review.body)
        }
        add("review-\(i)", review.submittedAt, review.author, line)
    }

    return Array(
        events.enumerated()
            .sorted { $0.element.at != $1.element.at ? $0.element.at > $1.element.at : $0.offset < $1.offset }
            .prefix(limit).map(\.element))
}
