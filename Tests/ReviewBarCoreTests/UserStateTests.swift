import Foundation
import Testing
@testable import ReviewBarCore

private func tempURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
        .appendingPathComponent("state.json")
}

private func mark(_ at: Date) -> Mark {
    Mark(at: at, until: nil, baseline: ChangeBaseline(bodyHash: "h", size: 1, latestAsk: nil))
}

private func summary(_ at: Date) -> CachedSummary {
    CachedSummary(
        baseline: ChangeBaseline(bodyHash: "h", size: 1, latestAsk: nil),
        ask: "a", topic: "t", createdAt: at, failures: 0)
}

@Suite struct UserStateTests {
    @Test func roundTrip() throws {
        let url = tempURL()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var state = UserState()
        state.done["a"] = mark(now)
        state.snoozed["b"] = Mark(at: now, until: now.addingTimeInterval(3600),
                                  baseline: ChangeBaseline(bodyHash: "x", size: 5, latestAsk: now))
        state.summaries["a"] = summary(now)
        state.lastSeen["a"] = now
        let store = StateStore(url: url)
        try store.save(state)
        #expect(store.load() == state)
    }

    @Test func missingFileLoadsEmpty() {
        #expect(StateStore(url: tempURL()).load() == UserState())
    }

    @Test func corruptFileMovedToBak() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        let store = StateStore(url: url)
        #expect(store.load() == UserState())
        let bak = url.deletingLastPathComponent().appendingPathComponent("state.json.bak")
        #expect(try String(contentsOf: bak, encoding: .utf8) == "not json")
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func corruptFileReplacesExistingBak() throws {
        let url = tempURL()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bak = dir.appendingPathComponent("state.json.bak")
        try Data("old".utf8).write(to: bak)
        try Data("new bad".utf8).write(to: url)
        #expect(StateStore(url: url).load() == UserState())
        #expect(try String(contentsOf: bak, encoding: .utf8) == "new bad")
    }

    @Test func pruneDropsUnseenAfter30Days() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let old = now.addingTimeInterval(-31 * 86400)
        let recent = now.addingTimeInterval(-29 * 86400)
        var state = UserState()
        for (key, seen) in [("old", old), ("recent", recent)] {
            state.done[key] = mark(seen)
            state.snoozed[key] = mark(seen)
            state.summaries[key] = summary(seen)
            state.lastSeen[key] = seen
        }
        state.done["noSeen"] = mark(old)
        state.prune(now: now)
        #expect(state.done.keys.sorted() == ["noSeen", "recent"])
        #expect(Array(state.snoozed.keys) == ["recent"])
        #expect(Array(state.summaries.keys) == ["recent"])
        #expect(Array(state.lastSeen.keys) == ["recent"])
    }
}
