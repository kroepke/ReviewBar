import Foundation

public actor SummaryQueue {
    private struct Job {
        var id: String
        var input: SummaryInput
        var baseline: ChangeBaseline
        var previousFailures: Int
    }

    private let summarizer: Summarizer
    private var pending: [Job] = []
    private var active: Set<String> = []
    private var running = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private var onResult: (@Sendable (String, CachedSummary) async -> Void)?

    public init(summarizer: Summarizer) { self.summarizer = summarizer }

    public func setOnResult(_ handler: (@Sendable (String, CachedSummary) async -> Void)?) {
        onResult = handler
    }

    public func enqueue(
        id: String, input: SummaryInput, baseline: ChangeBaseline, previousFailures: Int
    ) {
        guard active.insert(id).inserted else { return }
        pending.append(
            Job(id: id, input: input, baseline: baseline, previousFailures: previousFailures))
        if !running {
            running = true
            Task { await drain() }
        }
    }

    public func enqueue(_ job: SummaryJob) {
        enqueue(
            id: job.id, input: job.input, baseline: job.baseline,
            previousFailures: job.previousFailures)
    }

    public func waitUntilIdle() async {
        if !running { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }

    private func drain() async {
        while !pending.isEmpty {
            let job = pending.removeFirst()
            let summary: CachedSummary
            do {
                let result = try await summarizer.summarize(job.input)
                summary = CachedSummary(
                    baseline: job.baseline, ask: result.ask, topic: result.topic,
                    createdAt: Date(), failures: 0,
                    whatChanges: result.whatChanges, toWeigh: result.toWeigh, schemaVersion: 2)
            } catch {
                summary = CachedSummary(
                    baseline: job.baseline, ask: nil, topic: nil, createdAt: Date(),
                    failures: job.previousFailures + 1,
                    schemaVersion: 2)
            }
            // Free the id before the handler suspends, so a re-request made meanwhile isn't dropped.
            active.remove(job.id)
            if let onResult { await onResult(job.id, summary) }
        }
        running = false
        let waiters = idleWaiters
        idleWaiters = []
        for w in waiters { w.resume() }
    }
}

/// A planned summary job is stale if its cached summary changed (e.g. an earlier
/// refresh's job finished) while we were fetching its diff.
public func jobStillWanted(planned: CachedSummary?, current: CachedSummary?) -> Bool {
    planned == current
}
