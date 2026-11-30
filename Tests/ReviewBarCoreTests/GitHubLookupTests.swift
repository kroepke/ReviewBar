import Foundation
import Testing

@testable import ReviewBarCore

private func json(_ s: String) -> Data { Data(s.utf8) }

@Test func formatsPullWithFiles() throws {
    let pr = json("""
        {"title":"Add X","state":"open","merged":false,"draft":false,"user":{"login":"bob"},
         "base":{"ref":"master"},"head":{"ref":"feat/x","sha":"abc123"},
         "additions":10,"deletions":2,"changed_files":2,"body":"Body text"}
        """)
    let files = json("""
        [{"filename":"a/B.java","status":"modified","additions":8,"deletions":2},
         {"filename":"c.md","status":"added","additions":2,"deletions":0}]
        """)
    let out = try formatPull(pr, files: files)
    #expect(out == """
        title: Add X
        state: open
        author: bob
        base ← head: master ← feat/x
        head SHA: abc123
        +10 −2, 2 changed files
        body:
        Body text

        files:
        modified a/B.java (+8 −2)
        added c.md (+2 −0)
        """)
}

@Test func pullStateShowsMergedAndDraft() throws {
    let merged = json(#"{"title":"t","state":"closed","merged":true,"user":{"login":"a"},"base":{"ref":"m"},"head":{"ref":"h","sha":"s"},"additions":0,"deletions":0,"changed_files":0,"body":null}"#)
    #expect(try formatPull(merged, files: json("[]")).contains("state: closed (merged)"))
    let draft = json(#"{"title":"t","state":"open","draft":true,"user":{"login":"a"},"base":{"ref":"m"},"head":{"ref":"h","sha":"s"},"additions":0,"deletions":0,"changed_files":0}"#)
    #expect(try formatPull(draft, files: json("[]")).contains("state: open (draft)"))
}

@Test func formatsIssueWithComments() throws {
    let issue = json(#"{"title":"Bug","state":"open","user":{"login":"carol"},"body":"It breaks"}"#)
    let comments = json(#"[{"user":{"login":"dave"},"created_at":"2026-11-01T10:00:00Z","body":"Same here"}]"#)
    #expect(try formatIssue(issue, comments: comments) == """
        title: Bug
        state: open
        author: carol
        body:
        It breaks

        comments:
        dave 2026-11-01T10:00:00Z:
        Same here
        """)
}

@Test func formatsSearchResults() throws {
    let issues = json("""
        {"items":[{"repository_url":"https://api.github.com/repos/a/b","number":5,"title":"Fix it"},
                  {"repository_url":"https://api.github.com/repos/c/d","number":7,"title":"PR"}]}
        """)
    #expect(try formatSearch(issues, kind: .issues) == "a/b#5 Fix it\nc/d#7 PR")
    let code = json(#"{"items":[{"repository":{"full_name":"a/b"},"path":"src/X.java"}]}"#)
    #expect(try formatSearch(code, kind: .code) == "a/b src/X.java")
    #expect(try formatSearch(json(#"{"items":[]}"#), kind: .code) == "no results")
}

@Test func searchCapsAt20Results() throws {
    let items = (1...30).map { #"{"repository":{"full_name":"a/b"},"path":"f\#($0)"}"# }.joined(separator: ",")
    let out = try formatSearch(json(#"{"items":[\#(items)]}"#), kind: .code)
    #expect(out.split(separator: "\n").count == 20)
}

@Test func lookupOutputIsCapped() throws {
    let big = String(repeating: "x", count: 300 * 1024)
    let issue = json(#"{"title":"t","state":"open","user":{"login":"a"},"body":"\#(big)"}"#)
    let out = try formatIssue(issue, comments: json("[]"))
    #expect(out.utf8.count <= 200 * 1024 + 20)
    #expect(out.hasSuffix("[truncated]"))
}

@Test func lookupRequestsRejectInvalidRepo() async {
    let api = GitHubAPI()
    await #expect(throws: ReadError.self) { try await api.pullSummary(owner: "x.invalid/a", repo: "b", number: 1) }
    await #expect(throws: ReadError.self) { try await api.issueSummary(owner: "a", repo: "..", number: 1) }
    await #expect(throws: ReadError.self) { try await api.pullDiff(owner: "a", repo: "b", number: 0) }
    await #expect(throws: ReadError.self) { try await api.searchSummary("", kind: .code) }
}
