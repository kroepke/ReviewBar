import Foundation
import Testing
@testable import ReviewBarCore

private final class CountingRunner: ClaudeRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0
    private(set) var maxConcurrent = 0
    private(set) var calls = 0
    var shouldFail = false
    var delayNanos: UInt64 = 50_000_000

    func run(arguments: [String], stdin: Data, timeout: TimeInterval) async throws -> Data {
        lock.withLock {
            current += 1
            calls += 1
            maxConcurrent = max(maxConcurrent, current)
        }
        try? await Task.sleep(nanoseconds: delayNanos)
        lock.withLock { current -= 1 }
        if shouldFail { throw SummaryError.failed("boom") }
        let obj: [String: Any] = ["is_error": false, "structured_output": ["ask": "Sign-off", "topic": "API", "whatChanges": "Adds X", "toWeigh": "Risk Y"]]
        return try JSONSerialization.data(withJSONObject: obj)
    }
}

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [(String, CachedSummary)] = []
    func add(_ id: String, _ s: CachedSummary) { lock.withLock { items.append((id, s)) } }
    var all: [(String, CachedSummary)] { lock.withLock { items } }
}

private let baseline = ChangeBaseline(bodyHash: "h", size: 100, latestAsk: nil)

private func input() -> SummaryInput {
    SummaryInput(
        item: makeItem(), ask: Ask(at: day("2026-11-29"), text: "Review requested"),
        team: TeamContext(team: "Graylog2/architecture", members: []), diff: nil)
}

@Suite struct SummaryQueueTests {
    @Test func queueDedupesAndRunsSerially() async {
        let runner = CountingRunner()
        let queue = SummaryQueue(summarizer: Summarizer(runner: runner))
        let got = Collector()
        await queue.setOnResult { id, s in got.add(id, s) }
        await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 0)
        await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 0)
        await queue.enqueue(id: "B", input: input(), baseline: baseline, previousFailures: 0)
        await queue.waitUntilIdle()
        #expect(runner.calls == 2)
        #expect(runner.maxConcurrent == 1)
        #expect(got.all.map(\.0) == ["A", "B"])
        #expect(got.all[0].1.ask == "Sign-off")
        #expect(got.all[0].1.failures == 0)
        #expect(got.all[0].1.whatChanges == "Adds X")
        #expect(got.all[0].1.toWeigh == "Risk Y")
        #expect(got.all[0].1.schemaVersion == 2)
    }

    @Test func queueRecordsFailure() async {
        let runner = CountingRunner()
        runner.shouldFail = true
        let queue = SummaryQueue(summarizer: Summarizer(runner: runner))
        let got = Collector()
        await queue.setOnResult { id, s in got.add(id, s) }
        await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 1)
        await queue.waitUntilIdle()
        #expect(got.all.count == 1)
        #expect(got.all[0].1.ask == nil)
        #expect(got.all[0].1.topic == nil)
        #expect(got.all[0].1.failures == 2)
        #expect(got.all[0].1.baseline == baseline)
    }

    @Test func enqueueWhileInFlightIsDeduped() async throws {
        let runner = CountingRunner()
        runner.delayNanos = 100_000_000
        let queue = SummaryQueue(summarizer: Summarizer(runner: runner))
        await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 0)
        try await Task.sleep(nanoseconds: 30_000_000)  // A is now running
        await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 0)
        await queue.enqueue(id: "B", input: input(), baseline: baseline, previousFailures: 0)
        await queue.waitUntilIdle()
        #expect(runner.calls == 2)
        #expect(runner.maxConcurrent == 1)
    }

    @Test func enqueueDuringOnResultIsAccepted() async {
        let runner = CountingRunner()
        let queue = SummaryQueue(summarizer: Summarizer(runner: runner))
        let got = Collector()
        await queue.setOnResult { id, s in
            got.add(id, s)
            // The window may re-request the item while its result is being stored.
            if got.all.count == 1 {
                await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 0)
            }
        }
        await queue.enqueue(id: "A", input: input(), baseline: baseline, previousFailures: 0)
        await queue.waitUntilIdle()
        #expect(runner.calls == 2)
        #expect(got.all.map(\.0) == ["A", "A"])
    }

    @Test func jobStillWantedOnlyWhenSummaryUnchanged() {
        let s = CachedSummary(baseline: baseline, ask: "x", topic: nil, createdAt: day("2026-11-29"), failures: 0)
        #expect(jobStillWanted(planned: nil, current: nil))
        #expect(jobStillWanted(planned: s, current: s))
        #expect(!jobStillWanted(planned: nil, current: s))
    }
}
