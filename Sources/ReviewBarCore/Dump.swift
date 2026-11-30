import Foundation

public func dumpLines(_ snapshot: InboxSnapshot) -> [String] {
    func ref(_ item: InboxItem) -> String { "\(item.owner)/\(item.repo)#\(item.number) \(item.title)" }
    var lines: [String] = []
    if !snapshot.forYou.isEmpty {
        lines.append("== For you")
        for item in snapshot.forYou { lines.append("  \(ref(item))") }
    }
    if snapshot.teams.isEmpty {
        lines.append("== No teams configured (open ReviewBar Settings)")
    }
    for team in snapshot.teams {
        lines.append("== \(team.team.handle) (badge \(team.needsInputCount))")
        for tier in Tier.allCases {
            for entry in team.entries[tier] ?? [] {
                lines.append("[\(tier.rawValue)] \(ref(entry.item)) — \(entry.classification.reason)")
                if let ask = entry.summary?.ask { lines.append("    ask: \(ask)") }
            }
        }
    }
    return lines
}
