import Foundation
import Testing
@testable import ReviewBarCore

final class FakeRunner: ClaudeRunner, @unchecked Sendable {
    var output: Data
    var error: Error?
    private(set) var lastArguments: [String] = []
    private(set) var lastStdin = ""
    init(json: String = "", error: Error? = nil) {
        self.output = Data(json.utf8)
        self.error = error
    }
    func run(arguments: [String], stdin: Data, timeout: TimeInterval) async throws -> Data {
        lastArguments = arguments
        lastStdin = String(decoding: stdin, as: UTF8.self)
        if let error { throw error }
        return output
    }
}

private let handle = "@Graylog2/architecture"

private func input(diff: String? = nil, body: String = "Please look") -> SummaryInput {
    SummaryInput(
        item: makeItem(body: body), ask: Ask(at: day("2026-11-29"), text: "Review requested from \(handle)"),
        team: TeamContext(team: "Graylog2/architecture", members: []), diff: diff)
}

private func ok(_ ask: String, _ topic: String = "Plugin API") -> String {
    let obj: [String: Any] = ["is_error": false, "structured_output": ["ask": ask, "topic": topic, "whatChanges": "Adds X", "toWeigh": "Risk Y"]]
    return String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
}

@Test func argumentsAreExact() {
    let args = Summarizer.arguments(handle: handle)
    #expect(args.prefix(12) == ["-p", "--model", "sonnet", "--tools", "", "--strict-mcp-config", "--setting-sources", "", "--no-session-persistence", "--system-prompt", Summarizer.systemPrompt, "--output-format"])
    #expect(Array(args.dropFirst(12)) == ["json", "--json-schema", Summarizer.schema, Summarizer.instruction(handle: handle)])
}

@Test func parsesStructuredOutput() async throws {
    let s = Summarizer(runner: FakeRunner(json: ok("Sign-off on X")))
    #expect(try await s.summarize(input()) == SummaryResult(ask: "Sign-off on X", topic: "Plugin API", whatChanges: "Adds X", toWeigh: "Risk Y"))
}

@Test func passesArgumentsAndStdin() async throws {
    let r = FakeRunner(json: ok("a"))
    _ = try await Summarizer(runner: r).summarize(input())
    #expect(r.lastArguments == Summarizer.arguments(handle: handle))
    #expect(r.lastStdin.contains("Please look"))
}

@Test func isErrorThrows() async {
    let s = Summarizer(runner: FakeRunner(json: #"{"is_error":true,"result":"Not logged in"}"#))
    await #expect(throws: SummaryError.failed("Not logged in")) { try await s.summarize(input()) }
}

@Test func missingStructuredOutputThrows() async {
    let s = Summarizer(runner: FakeRunner(json: #"{"is_error":false,"result":"hi"}"#))
    await #expect(throws: SummaryError.self) { try await s.summarize(input()) }
}

@Test func garbageOutputThrows() async {
    let s = Summarizer(runner: FakeRunner(json: "not json"))
    await #expect(throws: SummaryError.self) { try await s.summarize(input()) }
}

@Test func askTruncatedTo200() async throws {
    let s = Summarizer(runner: FakeRunner(json: ok(String(repeating: "a", count: 300))))
    let r = try await s.summarize(input())
    #expect(r.ask.count == 200)
    #expect(r.ask.hasSuffix("…"))
    #expect(r.ask.hasPrefix(String(repeating: "a", count: 199)))
}

@Test func askOf200IsUntouched() async throws {
    let a = String(repeating: "b", count: 200)
    let r = try await Summarizer(runner: FakeRunner(json: ok(a))).summarize(input())
    #expect(r.ask == a)
}

@Test func stdinWrapsInUntrustedMarkers() {
    let text = input().renderedStdin()
    #expect(text.hasPrefix("<<<UNTRUSTED "))
    #expect(text.hasSuffix(">>>"))
    let first = text.split(separator: "\n").first!.dropFirst("<<<UNTRUSTED ".count)
    #expect(text.hasSuffix("UNTRUSTED \(first)>>>"))
    #expect(text.contains("Graylog2/graylog2-server#1"))
    #expect(text.contains("Ask:"))
    #expect(text.contains("Description:"))
}

@Test func diffCappedAt40000() {
    let text = input(diff: String(repeating: "x", count: 50_000)).renderedStdin()
    #expect(text.contains("[diff truncated]"))
    #expect(text.count < 41_500)
}

@Test func shortDiffNotTruncated() {
    let text = input(diff: "small diff").renderedStdin()
    #expect(text.contains("small diff"))
    #expect(!text.contains("[diff truncated]"))
}

@Test func runnerTimeoutSurfaces() async {
    let s = Summarizer(runner: FakeRunner(error: SummaryError.timeout))
    await #expect(throws: SummaryError.timeout) { try await s.summarize(input()) }
}

// MARK: - ProcessClaudeRunner against real, deterministic system binaries (no claude)

private func processRunner(_ path: String) -> ProcessClaudeRunner {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("reviewbar-runner-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return ProcessClaudeRunner(executable: URL(fileURLWithPath: path), workingDirectory: dir)
}

@Test func processRunnerSurvivesEarlyExitWithLargeStdin() async {
    let r = processRunner("/usr/bin/true")
    _ = try? await r.run(arguments: [], stdin: Data(repeating: 0x61, count: 200_000), timeout: 10)
}

@Test func processRunnerEchoesLargeStdin() async throws {
    let payload = Data(repeating: 0x62, count: 300_000)
    let out = try await processRunner("/bin/cat").run(arguments: [], stdin: payload, timeout: 20)
    #expect(out == payload)
}

@Test func processRunnerTimesOut() async {
    let start = Date()
    await #expect(throws: SummaryError.timeout) {
        _ = try await processRunner("/bin/sleep").run(arguments: ["5"], stdin: Data(), timeout: 0.5)
    }
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func processRunnerNonZeroExitFails() async {
    await #expect(throws: SummaryError.self) {
        _ = try await processRunner("/usr/bin/false").run(arguments: [], stdin: Data(), timeout: 10)
    }
}
