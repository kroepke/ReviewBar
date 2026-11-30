import Foundation

public enum TurnStatus: String, Codable {
    case running, done, stopped, failed
}

public struct Turn: Codable, Hashable, Identifiable {
    public var id: UUID
    public var question: String
    public var answer: String
    public var startedAt: Date
    public var duration: TimeInterval?
    public var lookups: [String]
    public var status: TurnStatus
    public var error: String?

    public init(
        id: UUID = UUID(), question: String, answer: String, startedAt: Date,
        duration: TimeInterval? = nil, lookups: [String] = [], status: TurnStatus,
        error: String? = nil
    ) {
        self.id = id
        self.question = question
        self.answer = answer
        self.startedAt = startedAt
        self.duration = duration
        self.lookups = lookups
        self.status = status
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        question = try c.decodeIfPresent(String.self, forKey: .question) ?? ""
        answer = try c.decodeIfPresent(String.self, forKey: .answer) ?? ""
        startedAt = try c.decodeIfPresent(Date.self, forKey: .startedAt) ?? Date(timeIntervalSince1970: 0)
        duration = try c.decodeIfPresent(TimeInterval.self, forKey: .duration)
        lookups = try c.decodeIfPresent([String].self, forKey: .lookups) ?? []
        status = (try? c.decodeIfPresent(TurnStatus.self, forKey: .status)) ?? .failed
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

public struct Conversation: Codable, Hashable {
    public var itemID: String
    public var sessionID: String?
    public var baseline: ChangeBaseline?
    public var turns: [Turn]
    /// Turns from before a substantial change started a fresh session.
    public var previousTurns: [Turn]

    public init(
        itemID: String, sessionID: String?, baseline: ChangeBaseline? = nil,
        turns: [Turn] = [], previousTurns: [Turn] = []
    ) {
        self.itemID = itemID
        self.sessionID = sessionID
        self.baseline = baseline
        self.turns = turns
        self.previousTurns = previousTurns
    }

    private enum CodingKeys: String, CodingKey {
        case itemID, sessionID, baseline, turns, previousTurns
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        itemID = try c.decode(String.self, forKey: .itemID)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        baseline = try c.decodeIfPresent(ChangeBaseline.self, forKey: .baseline)
        turns = try c.decodeIfPresent([Turn].self, forKey: .turns) ?? []
        previousTurns = try c.decodeIfPresent([Turn].self, forKey: .previousTurns) ?? []
    }
}

/// One JSON file per item under `directory`, named after the sanitized item node id.
public struct ConversationStore {
    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ReviewBar/conversations", isDirectory: true)
    }

    static func fileName(for itemID: String) -> String {
        let safe = itemID.unicodeScalars.map { s -> Character in
            switch s {
            case "A"..."Z", "a"..."z", "0"..."9", "_", "-": return Character(s)
            default: return "_"
            }
        }
        return String(safe) + ".json"
    }

    private func url(for itemID: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: itemID))
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// nil if there is no file. A file that doesn't decode is moved aside to `<name>.json.bak`
    /// (replacing an older one) so the next save doesn't silently destroy it.
    public func load(itemID: String) -> Conversation? {
        let file = url(for: itemID)
        guard let data = try? Data(contentsOf: file) else { return nil }
        if let conversation = try? decoder.decode(Conversation.self, from: data) { return conversation }
        let backup = file.appendingPathExtension("bak")
        let fm = FileManager.default
        try? fm.removeItem(at: backup)
        try? fm.moveItem(at: file, to: backup)
        return nil
    }

    public func save(_ conversation: Conversation) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(conversation)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url(for: conversation.itemID), options: .atomic)
    }

    /// Deletes conversation files whose names don't belong to `ids`; other files are left alone.
    public func prune(keeping ids: Set<String>) {
        let fm = FileManager.default
        let keep = Set(ids.map(Self.fileName(for:)))
        guard let files = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in files where name.hasSuffix(".json") && !keep.contains(name) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
