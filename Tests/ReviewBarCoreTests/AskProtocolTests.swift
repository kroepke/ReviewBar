import Foundation
import Testing

@testable import ReviewBarCore

private let bin = "/Applications/ReviewBar.app/Contents/MacOS/ReviewBar"

private func exactPrefix(model: String = "opus", effort: String = "high") -> [String] {
    [
        "-p", "--model", model, "--effort", effort, "--tools", "Bash",
        "--allowedTools", "Bash(\(bin) --gh-read:*)", "Bash(\(bin) --gh-pr:*)", "Bash(\(bin) --gh-pr-diff:*)",
        "Bash(\(bin) --gh-issue:*)", "Bash(\(bin) --gh-search-issues:*)", "Bash(\(bin) --gh-search-code:*)",
        "--strict-mcp-config", "--setting-sources", "",
        "--system-prompt", AskArguments.systemPrompt(binaryPath: bin),
        "--output-format", "stream-json", "--verbose", "--include-partial-messages",
    ]
}

private func streamFixtureLines() -> [String] {
    let url = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/ask-stream.jsonl")
    let text = try! String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n").map(String.init)
}

@Test func argumentsExactOrderNew() {
    let args = AskArguments.build(
        config: Config(), binaryPath: bin, session: .new("U"), question: "why?")
    #expect(args == exactPrefix() + ["--session-id", "U", "why?"])
}

@Test func argumentsResumeAndBudget() {
    var config = Config()
    config.askModel = "sonnet"
    config.askEffort = "low"
    config.askMaxBudgetUSD = 2
    let args = AskArguments.build(
        config: config, binaryPath: bin, session: .resume("S"), question: "more?")
    #expect(args == exactPrefix(model: "sonnet", effort: "low")
        + ["--resume", "S", "--max-budget-usd", "2.0", "more?"])
}

@Test func systemPromptMentionsBinary() {
    let prompt = AskArguments.systemPrompt(binaryPath: "/x/y")
    for command in [
        "/x/y --gh-read owner/repo path ref", "/x/y --gh-pr owner/repo number", "/x/y --gh-pr-diff owner/repo number",
        "/x/y --gh-issue owner/repo number", "/x/y --gh-search-issues \"query\"", "/x/y --gh-search-code \"query\"",
    ] {
        #expect(prompt.contains(command), "\(command)")
    }
    #expect(prompt.contains("literal absolute path"))
    #expect(!prompt.contains("gh pr view") && !prompt.contains("gh issue view"))
}

@Test func allowListHasNoWriteCapableRule() {
    let args = AskArguments.build(config: Config(), binaryPath: bin, session: .new("U"), question: "q")
    let start = args.firstIndex(of: "--allowedTools")! + 1
    let end = args.firstIndex(of: "--strict-mcp-config")!
    let rules = Array(args[start..<end])
    #expect(rules == [
        "Bash(\(bin) --gh-read:*)", "Bash(\(bin) --gh-pr:*)", "Bash(\(bin) --gh-pr-diff:*)",
        "Bash(\(bin) --gh-issue:*)", "Bash(\(bin) --gh-search-issues:*)", "Bash(\(bin) --gh-search-code:*)",
    ])
    for r in rules {
        #expect(r != "Bash" && r != "Bash(*)")
        #expect(r.hasPrefix("Bash(\(bin) --gh-") && r.hasSuffix(":*)"))
        for raw in ["gh api", "gh pr", "gh issue", "gh search", "Bash(gh"] {
            #expect(!r.contains(raw), "\(r) contains \(raw)")
        }
    }
}

@Test func configDefaultsAndParsing() {
    let c = Config()
    #expect(c.askModel == "opus" && c.askEffort == "high" && c.askMaxBudgetUSD == nil)
}

@Test func contextCapsDiffAt150k() {
    let item = makeItem()
    let ask = Ask(at: day("2026-11-29"), text: "Please review")
    let big = String(repeating: "x", count: 200_000)
    let out = AskContext.renderedStdin(item: item, ask: ask, handle: "@Graylog2/architecture", diff: big)
    #expect(out.contains(String(repeating: "x", count: 150_000)))
    #expect(!out.contains(String(repeating: "x", count: 150_001)))
    #expect(out.contains("[diff truncated]"))
    let small = AskContext.renderedStdin(item: item, ask: ask, handle: "@a", diff: "tiny")
    #expect(!small.contains("[diff truncated]"))
}

@Test func contextIncludesEverythingInsideMarkers() {
    let item = makeItem(
        author: "bob", title: "Add feature", body: "the body",
        comments: [ReviewBarCore.Comment(author: "carol", createdAt: day("2026-11-01"), body: "looks odd")],
        reviews: [Review(author: "dave", submittedAt: day("2026-11-02"), body: "fix it", state: "CHANGES_REQUESTED")])
    let out = AskContext.renderedStdin(
        item: item, ask: Ask(at: day("2026-11-03"), text: "Review requested"), handle: "@x", diff: "DIFF")
    let lines = out.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let nonce = String(lines[0].dropFirst("<<<UNTRUSTED ".count))
    #expect(!nonce.isEmpty)
    #expect(lines.last == "UNTRUSTED \(nonce)>>>")
    for needle in [
        "Add feature", "Graylog2/graylog2-server#1", "Author: bob", "Ask: Review requested",
        "the body", "carol", "looks odd", "dave", "CHANGES_REQUESTED", "fix it", "DIFF",
    ] {
        #expect(out.contains(needle), "missing \(needle)")
    }
}

@Test func parsesFixtureStream() {
    let events = streamFixtureLines().map(parseStreamLine)
    #expect(events.contains { if case .textDelta = $0 { return true } else { return false } })
    let tools = events.compactMap { e -> String? in
        if case .toolUse(let name, let summary) = e, name == "Bash" { return summary } else { return nil }
    }
    #expect(tools.count == 1)
    #expect(tools.first?.hasPrefix("gh pr view") == true)
    let inits = events.compactMap { e -> String? in
        if case .sessionInit(let id) = e { return id } else { return nil }
    }
    #expect(inits.count == 1 && !inits[0].isEmpty)
    let results = events.compactMap { e -> (Bool, String, Int?)? in
        if case .result(let err, let text, let ms) = e { return (err, text, ms) } else { return nil }
    }
    #expect(results.count == 1)
    #expect(results[0].0 == false)
    #expect(results[0].1.contains("Example pull request title"))
    #expect(results[0].2 == 4549)
    // Text comes only from stream deltas, so it is not counted twice.
    let text = events.compactMap { e -> String? in
        if case .textDelta(let t) = e { return t } else { return nil }
    }.joined()
    #expect(text == results[0].1)
}

@Test func parseNeverThrowsOnJunk() {
    for line in ["", "not json", "[]", "{}", #"{"type":"stream_event"}"#, #"{"type":"assistant","message":5}"#,
                 #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"input_json_delta"}}}"#] {
        #expect(parseStreamLine(line) == .other)
    }
}

@Test func nonBashToolUsesNameAsSummary() {
    let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/x"}}]}}"#
    #expect(parseStreamLine(line) == .toolUse(name: "Read", summary: "Read"))
}

@Test func longBashCommandTruncatedTo120() {
    let cmd = String(repeating: "a", count: 300)
    let line = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"\#(cmd)"}}]}}"#
    #expect(parseStreamLine(line) == .toolUse(name: "Bash", summary: String(repeating: "a", count: 120)))
}

@Test func errorResultParsed() {
    let line = #"{"type":"result","is_error":true,"result":"No conversation found"}"#
    #expect(parseStreamLine(line) == .result(isError: true, text: "No conversation found", durationMS: nil))
}

@Test func errorSubtypeIsError() {
    let line = #"{"type":"result","subtype":"error_max_budget_usd","is_error":false}"#
    #expect(parseStreamLine(line) == .result(isError: true, text: "error_max_budget_usd", durationMS: nil))
}

@Test func successSubtypeStillSuccess() {
    let result = streamFixtureLines().map(parseStreamLine).compactMap { e -> Bool? in
        if case .result(let err, _, _) = e { return err } else { return nil }
    }
    #expect(result == [false])
}
