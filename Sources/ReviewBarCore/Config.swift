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

public struct Config: Equatable {
    /// nil = not configured yet (first run); [] = configured with no teams.
    public var teams: [String]? = nil
    public var refreshMinutes: Double = 5
    public var askModel: String = "opus"
    public var askEffort: String = "high"
    public var askMaxBudgetUSD: Double? = nil

    public init() {}

    public var watchedTeams: [String] { teams ?? [] }

    public static let fileURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/reviewbar/config.json")

    public static func load() -> Config { ConfigStore().load().config }
}

/// The values the Settings menus offer. Other well-typed values are kept and shown as custom.
public enum ConfigChoices {
    public static let refreshMinutes: [Double] = [1, 2, 5, 10, 15, 30, 60]
    public static let models = ["opus", "sonnet", "haiku"]
    public static let efforts = ["low", "medium", "high", "xhigh", "max"]
}

public struct ConfigLoad {
    public var config: Config
    /// Why the file couldn't be used, e.g. "not valid JSON"; nil when fine or absent.
    public var problem: String?

    public init(config: Config, problem: String?) {
        self.config = config
        self.problem = problem
    }

    public func problemMessage(path: String = Config.fileURL.path) -> String? {
        problem.map { "config.json couldn't be read: \($0) — fix or delete \(path)" }
    }
}

public enum ConfigError: Error, Equatable {
    case unreadable(String)
}

/// Reads and writes config.json. Saving only touches the keys Settings manages and keeps
/// everything else (askMaxBudgetUSD, unknown keys). A broken file is never overwritten.
public struct ConfigStore {
    public let url: URL

    public init(url: URL = Config.fileURL) { self.url = url }

    public func load() -> ConfigLoad {
        switch readObject() {
        case .missing:
            return ConfigLoad(config: Config(), problem: nil)
        case .broken(let reason):
            return ConfigLoad(config: Config(), problem: reason)
        case .object(let obj):
            return Self.decode(obj)
        }
    }

    public func save(_ config: Config) throws {
        var obj: [String: Any]
        switch readObject() {
        case .missing: obj = [:]
        case .broken(let reason): throw ConfigError.unreadable(reason)
        case .object(let existing):
            if let reason = Self.decode(existing).problem { throw ConfigError.unreadable(reason) }
            obj = existing
        }
        if let teams = config.teams { obj["teams"] = teams } else { obj.removeValue(forKey: "teams") }
        obj["refreshMinutes"] = config.refreshMinutes
        obj["askModel"] = config.askModel
        obj["askEffort"] = config.askEffort
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private enum Raw { case missing, broken(String), object([String: Any]) }

    private func readObject() -> Raw {
        guard let data = try? Data(contentsOf: url) else { return .missing }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .broken("not valid JSON")
        }
        return .object(obj)
    }

    private static func decode(_ obj: [String: Any]) -> ConfigLoad {
        var config = Config()
        func wrongType(_ key: String) -> ConfigLoad {
            ConfigLoad(config: Config(), problem: "\"\(key)\" has the wrong type")
        }
        if let raw = obj["teams"] {
            guard let teams = raw as? [String] else { return wrongType("teams") }
            config.teams = teams
        }
        if let raw = obj["refreshMinutes"] {
            guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else {
                return wrongType("refreshMinutes")
            }
            if n.doubleValue >= 1 { config.refreshMinutes = n.doubleValue }
        }
        if let raw = obj["askModel"] {
            guard let model = raw as? String else { return wrongType("askModel") }
            if !model.isEmpty { config.askModel = model }
        }
        if let raw = obj["askEffort"] {
            guard let effort = raw as? String else { return wrongType("askEffort") }
            if !effort.isEmpty { config.askEffort = effort }
        }
        if let budget = (obj["askMaxBudgetUSD"] as? NSNumber)?.doubleValue, budget > 0 {
            config.askMaxBudgetUSD = budget
        }
        return ConfigLoad(config: config, problem: nil)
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

