import Foundation
import Testing
@testable import ReviewBarCore

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func store(writing data: Data) -> (StateStore, URL) {
    let dir = tempDir()
    let url = dir.appendingPathComponent("state.json")
    try! data.write(to: url)
    return (StateStore(url: url), dir)
}

@Suite struct StateCompatTests {
    @Test func loadsV1StateUnchanged() {
        let (store, dir) = store(writing: fixture("state-v1"))
        let state = store.load()
        #expect(state.done.count == 1)
        #expect(state.snoozed.count == 1)
        #expect(state.summaries.count == 2)
        #expect(state.lastSeen.count == 2)
        #expect(state.snoozed.values.first?.until != nil)
        #expect(!FileManager.default.fileExists(
            atPath: dir.appendingPathComponent("state.json.bak").path))
    }

    @Test func v1SummaryHasSchemaVersion1() {
        let (store, _) = store(writing: fixture("state-v1"))
        let summary = store.load().summaries.values.first!
        #expect(summary.schemaVersion == 1)
        #expect(summary.whatChanges == nil)
        #expect(summary.toWeigh == nil)
    }

    @Test func missingTopLevelKeysAreEmpty() throws {
        let decoder = JSONDecoder()
        let state = try decoder.decode(UserState.self, from: Data(#"{"done":{}}"#.utf8))
        #expect(state.summaries.isEmpty)
        #expect(state.snoozed.isEmpty)
        #expect(state.lastSeen.isEmpty)
    }

    @Test func v2RoundTrip() throws {
        let dir = tempDir()
        let store = StateStore(url: dir.appendingPathComponent("state.json"))
        var state = UserState()
        state.summaries["a"] = CachedSummary(
            baseline: ChangeBaseline(bodyHash: "h", size: 1, latestAsk: nil),
            ask: "a", topic: "t", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            failures: 0, whatChanges: "changed", toWeigh: "weigh")
        try store.save(state)
        let loaded = store.load()
        #expect(loaded == state)
        #expect(loaded.summaries["a"]?.schemaVersion == 2)
        #expect(loaded.summaries["a"]?.whatChanges == "changed")
        #expect(loaded.summaries["a"]?.toWeigh == "weigh")
    }
}
