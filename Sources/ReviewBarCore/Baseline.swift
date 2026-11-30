import CryptoKit
import Foundation

/// Snapshot of an item taken when the user marks it done or snoozed; used to decide
/// whether later changes are big enough to bring it back.
public struct ChangeBaseline: Codable, Hashable {
    public var bodyHash: String
    public var size: Int
    public var latestAsk: Date?

    public init(bodyHash: String, size: Int, latestAsk: Date?) {
        self.bodyHash = bodyHash
        self.size = size
        self.latestAsk = latestAsk
    }

    public init(item: InboxItem, latestAsk: Date?) {
        let digest = SHA256.hash(data: Data(item.body.utf8))
        self.init(
            bodyHash: digest.map { String(format: "%02x", $0) }.joined(),
            size: item.size, latestAsk: latestAsk)
    }
}

/// Substantial = body hash changed, or a later ask, or |size − old size| > max(50, 20% of old size).
public func isSubstantialChange(from old: ChangeBaseline, to new: ChangeBaseline) -> Bool {
    if old.bodyHash != new.bodyHash { return true }
    if let newAsk = new.latestAsk, old.latestAsk.map({ newAsk > $0 }) ?? true { return true }
    let threshold = max(50.0, Double(old.size) * 0.2)
    return Double(abs(new.size - old.size)) > threshold
}

/// A "done" or "snoozed" mark (`until` is set for snoozes only).
public struct Mark: Codable, Hashable {
    public var at: Date
    public var until: Date?
    public var baseline: ChangeBaseline

    public init(at: Date, until: Date?, baseline: ChangeBaseline) {
        self.at = at
        self.until = until
        self.baseline = baseline
    }
}
