import Foundation
import Testing
@testable import ReviewBarCore

private func v2Output(_ fields: [String: String]) -> String {
    let obj: [String: Any] = ["is_error": false, "structured_output": fields]
    return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
}

private func v2Input(handle: String = "@Graylog2/architecture") -> SummaryInput {
    SummaryInput(
        item: makeItem(), ask: Ask(at: day("2026-11-29"), text: "x"), handle: handle, diff: nil)
}

@Test func schemaHasV2Fields() {
    #expect(Summarizer.schema.contains(#""whatChanges":{"type":"string","maxLength":300}"#))
    #expect(Summarizer.schema.contains(#""toWeigh":{"type":"string","maxLength":300}"#))
    #expect(Summarizer.schema.contains(#""required":["ask","topic","whatChanges","toWeigh"]"#))
}

@Test func parsesV2StructuredOutput() async throws {
    let r = FakeRunner(json: v2Output([
        "ask": "Sign-off", "topic": "CI", "whatChanges": "Adds a job", "toWeigh": "Cost",
    ]))
    #expect(try await Summarizer(runner: r).summarize(v2Input())
        == SummaryResult(ask: "Sign-off", topic: "CI", whatChanges: "Adds a job", toWeigh: "Cost"))
}

@Test func v2FieldsTruncatedTo300() async throws {
    let long = String(repeating: "c", count: 400)
    let r = FakeRunner(json: v2Output(["ask": "a", "topic": "t", "whatChanges": long, "toWeigh": long]))
    let res = try await Summarizer(runner: r).summarize(v2Input())
    for text in [res.whatChanges, res.toWeigh] {
        #expect(text.count == 300)
        #expect(text.hasSuffix("…"))
        #expect(text.hasPrefix(String(repeating: "c", count: 299)))
    }
}

@Test func missingV2FieldsThrow() async {
    let r = FakeRunner(json: v2Output(["ask": "a", "topic": "t"]))
    await #expect(throws: SummaryError.self) { try await Summarizer(runner: r).summarize(v2Input()) }
}

@Test func v1CacheNeedsResummary() {
    let team = TeamContext(team: "Graylog2/architecture", members: [])
    let item = makeItem(requestEvents: [
        RequestEvent(createdAt: day("2026-11-29"), teamSlug: "architecture")
    ])
    let c = classify(item, team: team, done: nil, snoozed: nil, now: day("2026-11-30"))
    let entry = InboxEntry(item: item, classification: c, summary: nil, alsoAskedOfYou: false)
    #expect(entry.classification.tier == .needsInput)
    let base = ChangeBaseline(item: item, latestAsk: c.latestAsk?.at)
    func cached(_ v: Int) -> CachedSummary {
        CachedSummary(baseline: base, ask: "Sign-off", topic: "X", createdAt: day("2026-11-29"), failures: 0, schemaVersion: v)
    }
    #expect(needsSummary(entry, cached: cached(1)))
    #expect(needsSummary(entry, cached: cached(2)) == false)
}

@Test func jobForItemWithoutAskUsesNoAskText() {
    let item = makeItem()
    let job = summaryJob(for: item, classification: nil, handle: "@alice", state: UserState(), force: false)
    #expect(job?.input.ask.text == noAskText)
    #expect(job?.input.ask.at == item.createdAt)
    #expect(job?.baseline == ChangeBaseline(item: item, latestAsk: item.createdAt))
    #expect(job?.previousFailures == 0)
}

@Test func personalJobUsesLoginHandle() throws {
    let job = try #require(summaryJob(
        for: makeItem(), classification: nil, handle: "@alice", state: UserState(), force: false))
    #expect(job.input.handle == "@alice")
    #expect(Summarizer.arguments(handle: job.input.handle).last?.contains("@alice team") == true)
}

@Test func noJobWhenV2CurrentUnlessForced() throws {
    let item = makeItem()
    var state = UserState()
    state.summaries[item.id] = CachedSummary(
        baseline: ChangeBaseline(item: item, latestAsk: item.createdAt), ask: "a", topic: "t",
        createdAt: day("2026-11-29"), failures: 0, whatChanges: "w", toWeigh: "", schemaVersion: 2)
    #expect(summaryJob(for: item, classification: nil, handle: "@k", state: state, force: false) == nil)
    let forced = try #require(summaryJob(for: item, classification: nil, handle: "@k", state: state, force: true))
    #expect(forced.previousFailures == 0)
}

@Test func failureRulesForJobs() throws {
    let item = makeItem()
    func failed(_ n: Int) -> UserState {
        var s = UserState()
        s.summaries[item.id] = CachedSummary(
            baseline: ChangeBaseline(item: item, latestAsk: item.createdAt), ask: nil, topic: nil,
            createdAt: day("2026-11-29"), failures: n)
        return s
    }
    #expect(summaryJob(for: item, classification: nil, handle: "@k", state: failed(2), force: false)?.previousFailures == 2)
    #expect(summaryJob(for: item, classification: nil, handle: "@k", state: failed(3), force: false) == nil)
    #expect(summaryJob(for: item, classification: nil, handle: "@k", state: failed(3), force: true)?.previousFailures == 0)
}

@Test func v1CacheYieldsJobForAnyItem() {
    let item = makeItem()
    var state = UserState()
    state.summaries[item.id] = CachedSummary(
        baseline: ChangeBaseline(item: item, latestAsk: item.createdAt), ask: "a", topic: "t",
        createdAt: day("2026-11-29"), failures: 0, schemaVersion: 1)
    #expect(summaryJob(for: item, classification: nil, handle: "@k", state: state, force: false) != nil)
}
