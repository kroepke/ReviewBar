import Foundation
import Testing

@testable import ReviewBarCore

private func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("conv-\(UUID().uuidString)", isDirectory: true)
}

private func turn(_ q: String) -> Turn {
    Turn(
        id: UUID(), question: q, answer: "a", startedAt: Date(timeIntervalSince1970: 1_700_000_000),
        duration: 3.5, lookups: ["gh pr view 1"], status: .done, error: nil)
}

@Test func conversationRoundTrip() throws {
    let store = ConversationStore(directory: tempDir())
    var c = Conversation(itemID: "PR_kw1", sessionID: "S1")
    c.baseline = ChangeBaseline(bodyHash: "h", size: 10, latestAsk: nil)
    c.turns = [turn("one"), turn("two")]
    c.previousTurns = [turn("old")]
    try store.save(c)
    #expect(store.load(itemID: "PR_kw1") == c)
    #expect(store.load(itemID: "missing") == nil)
}

@Test func conversationDecodeIsTolerant() throws {
    let dir = tempDir()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data(#"{"itemID":"X"}"#.utf8).write(to: dir.appendingPathComponent("X.json"))
    let c = ConversationStore(directory: dir).load(itemID: "X")
    #expect(c?.itemID == "X" && c?.turns == [] && c?.previousTurns == [] && c?.sessionID == nil)
}

@Test func conversationFileNameSanitized() throws {
    let dir = tempDir()
    let store = ConversationStore(directory: dir)
    try store.save(Conversation(itemID: "PR_kw/x", sessionID: nil))
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("PR_kw_x.json").path))
    #expect(store.load(itemID: "PR_kw/x")?.itemID == "PR_kw/x")
}

@Test func pruneRemovesOthers() throws {
    let dir = tempDir()
    let store = ConversationStore(directory: dir)
    try store.save(Conversation(itemID: "keep", sessionID: nil))
    try store.save(Conversation(itemID: "drop", sessionID: nil))
    try Data("x".utf8).write(to: dir.appendingPathComponent("notes.txt"))
    store.prune(keeping: ["keep"])
    #expect(store.load(itemID: "keep") != nil)
    #expect(store.load(itemID: "drop") == nil)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("notes.txt").path))
}

@Test func undecodableConversationIsMovedAside() throws {
    let dir = tempDir()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("X.json")
    let bak = dir.appendingPathComponent("X.json.bak")
    try Data("old backup".utf8).write(to: bak)
    try Data("{not json".utf8).write(to: file)
    let store = ConversationStore(directory: dir)
    #expect(store.load(itemID: "X") == nil)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(try String(contentsOf: bak, encoding: .utf8) == "{not json")
    try store.save(Conversation(itemID: "X", sessionID: "S"))
    #expect(try String(contentsOf: bak, encoding: .utf8) == "{not json")
    #expect(store.load(itemID: "X")?.sessionID == "S")
}
