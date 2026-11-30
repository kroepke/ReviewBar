import Foundation

// MARK: - Config  (~/.config/reviewbar/config.json, optional)
//
// {
//   "teams": ["Graylog2/architecture"],
//   "refreshMinutes": 5,
//   "askModel": "opus",
//   "askEffort": "high",
//   "askMaxBudgetUSD": 2
// }

public struct Config {
    public var teams: [String] = ["Graylog2/architecture"]
    public var refreshMinutes: Double = 5
    public var askModel: String = "opus"
    public var askEffort: String = "high"
    public var askMaxBudgetUSD: Double? = nil

    public static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/reviewbar/config.json")

    public static func load() -> Config {
        var config = Config()
        guard let data = try? Data(contentsOf: fileURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return config }
        if let teams = obj["teams"] as? [String] { config.teams = teams }
        if let minutes = (obj["refreshMinutes"] as? NSNumber)?.doubleValue, minutes >= 1 {
            config.refreshMinutes = minutes
        }
        if let model = obj["askModel"] as? String, !model.isEmpty { config.askModel = model }
        if let effort = obj["askEffort"] as? String, !effort.isEmpty { config.askEffort = effort }
        if let budget = (obj["askMaxBudgetUSD"] as? NSNumber)?.doubleValue, budget > 0 {
            config.askMaxBudgetUSD = budget
        }
        return config
    }
}

// MARK: - GitHub URLs for "open in browser"

public enum GitHubLinks {
    public static let reviewRequested = URL(string: "https://github.com/pulls/review-requested")!

    public static func teamSearch(_ team: String) -> URL {
        var c = URLComponents(string: "https://github.com/pulls")!
        c.queryItems = [URLQueryItem(name: "q", value: "is:open is:pr draft:false archived:false team-review-requested:\(team)")]
        return c.url!
    }
}

