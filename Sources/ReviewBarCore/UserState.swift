import Foundation

/// A cached Claude summary for a tier-1 item, keyed by item id in `UserState.summaries`.
public struct CachedSummary: Codable, Hashable {
    public var baseline: ChangeBaseline
    public var ask: String?
    public var topic: String?
    public var createdAt: Date
    public var failures: Int
    public var whatChanges: String?
    public var toWeigh: String?
    /// 1 = written by the first release (no `whatChanges`/`toWeigh`); 2 = current.
    public var schemaVersion: Int

    public init(
        baseline: ChangeBaseline, ask: String?, topic: String?, createdAt: Date, failures: Int,
        whatChanges: String? = nil, toWeigh: String? = nil, schemaVersion: Int = 2
    ) {
        self.baseline = baseline
        self.ask = ask
        self.topic = topic
        self.createdAt = createdAt
        self.failures = failures
        self.whatChanges = whatChanges
        self.toWeigh = toWeigh
        self.schemaVersion = schemaVersion
    }

    private enum CodingKeys: String, CodingKey {
        case baseline, ask, topic, createdAt, failures, whatChanges, toWeigh, schemaVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        baseline = try c.decode(ChangeBaseline.self, forKey: .baseline)
        ask = try c.decodeIfPresent(String.self, forKey: .ask)
        topic = try c.decodeIfPresent(String.self, forKey: .topic)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        failures = try c.decodeIfPresent(Int.self, forKey: .failures) ?? 0
        whatChanges = try c.decodeIfPresent(String.self, forKey: .whatChanges)
        toWeigh = try c.decodeIfPresent(String.self, forKey: .toWeigh)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
    }
}

/// Everything the app persists between launches, keyed by item id.
public struct UserState: Codable, Equatable {
    public var done: [String: Mark]
    public var snoozed: [String: Mark]
    public var summaries: [String: CachedSummary]
    public var lastSeen: [String: Date]

    public init(
        done: [String: Mark] = [:], snoozed: [String: Mark] = [:],
        summaries: [String: CachedSummary] = [:], lastSeen: [String: Date] = [:]
    ) {
        self.done = done
        self.snoozed = snoozed
        self.summaries = summaries
        self.lastSeen = lastSeen
    }

    private enum CodingKeys: String, CodingKey { case done, snoozed, summaries, lastSeen }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        done = try c.decodeIfPresent([String: Mark].self, forKey: .done) ?? [:]
        snoozed = try c.decodeIfPresent([String: Mark].self, forKey: .snoozed) ?? [:]
        summaries = try c.decodeIfPresent([String: CachedSummary].self, forKey: .summaries) ?? [:]
        lastSeen = try c.decodeIfPresent([String: Date].self, forKey: .lastSeen) ?? [:]
    }

    /// Drops every key last seen more than 30 days ago. Keys without a lastSeen entry are kept.
    public mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-30 * 86400)
        let stale = lastSeen.filter { $0.value < cutoff }.keys
        for key in stale {
            done[key] = nil
            snoozed[key] = nil
            summaries[key] = nil
            lastSeen[key] = nil
        }
    }
}

/// Reads and writes `UserState` as JSON on disk.
public struct StateStore {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ReviewBar/state.json")
    }

    /// Never throws: missing file gives empty state; unreadable data is moved to `state.json.bak`.
    public func load() -> UserState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return UserState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url),
            let state = try? decoder.decode(UserState.self, from: data)
        {
            return state
        }
        let bak = url.deletingLastPathComponent().appendingPathComponent("state.json.bak")
        try? fm.removeItem(at: bak)
        try? fm.moveItem(at: url, to: bak)
        return UserState()
    }

    public func save(_ state: UserState) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(state)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
