import Testing

@testable import ReviewBarCore

private func parse(_ a: [String]) -> CommandMode? { try? parseCommand(["bin"] + a).get() }

@Test func noArgsIsApp() {
    #expect(try! parseCommand(["bin"]).get() == .app)
}

@Test func dumpModes() {
    #expect(parse(["--dump"]) == .dump(summaries: false))
    #expect(parse(["--dump", "--summaries"]) == .dump(summaries: true))
    #expect(parse(["--dump", "--gh-read"]) == nil)
    #expect(parse(["--dump", "--summaries", "x"]) == nil)
}

@Test func ghReadParses() {
    #expect(
        parse(["--gh-read", "Graylog2/graylog2-server", "README.md", "abc123"])
            == .ghRead(owner: "Graylog2", repo: "graylog2-server", path: "README.md", ref: "abc123"))
    #expect(
        parse(["--gh-read", "a/b", "/src/x.java"]) == .ghRead(owner: "a", repo: "b", path: "src/x.java", ref: nil))
    #expect(parse(["--gh-read", "a/b", "."]) == .ghRead(owner: "a", repo: "b", path: ".", ref: nil))
    #expect(
        parse(["--gh-read", "a/b", "p", "feature/x-1.2"])
            == .ghRead(owner: "a", repo: "b", path: "p", ref: "feature/x-1.2"))
}

@Test func ghReadRejectsTrailingModes() {
    #expect(parse(["--gh-read", "a/b", "README.md", "abc", "--dump"]) == nil)
    #expect(parse(["--gh-read", "a/b"]) == nil)
    #expect(parse(["--gh-read", "a/b", "x", "--dump"]) == nil)
}

@Test func ghReadRejectsCraftedArguments() {
    #expect(parse(["--gh-read", "a/b", "../../etc"]) == nil)
    #expect(parse(["--gh-read", "a/b", "../x"]) == nil)
    #expect(parse(["--gh-read", "a/b;rm", "x"]) == nil)
    #expect(parse(["--gh-read", "a/b", "x;rm"]) == nil)
    #expect(parse(["--gh-read", "a/b", "-x"]) == nil)
    #expect(parse(["--gh-read", "a/b", "x", "ref;rm"]) == nil)
    #expect(parse(["--gh-read", "a/b", "x", "a b"]) == nil)
    #expect(parse(["--gh-read", "a/b", ""]) == nil)
    #expect(parse(["--gh-read", "a/b", "a//b"]) == nil)
    #expect(parse(["--gh-read", "a/b", "x", "-"]) == nil)
    #expect(parse(["--gh-read", "a/b/c", "x"]) == nil)
}

@Test func modeOnlyFromFirstArg() {
    #expect(parse(["x", "--dump"]) == nil)
    #expect(parse(["-NSDocumentRevisionsDebugMode", "YES"]) == .app)
    #expect(parse(["--gh-read", "a/b", "p", "--summaries"]) == nil)
    #expect(parse(["p", "--gh-read", "a/b", "x"]) == nil)
}

@Test func askParses() {
    #expect(
        parse(["--ask", "Graylog2/graylog2-server#28212", "why?", "--resume"])
            == .ask(owner: "Graylog2", repo: "graylog2-server", number: 28212, question: "why?", resume: true))
    #expect(
        parse(["--ask", "a/b#1", "q"]) == .ask(owner: "a", repo: "b", number: 1, question: "q", resume: false))
    #expect(parse(["--ask", "a/b", "q"]) == nil)
    #expect(parse(["--ask", "a/b#1", "q", "--dump"]) == nil)
}

@Test func validateRejectsTraversalAndShell() {
    #expect(!validateReadArgs(repo: "a/b", path: "../../etc"))
    #expect(!validateReadArgs(repo: "a/b", path: "a/../b"))
    #expect(!validateReadArgs(repo: "a/b", path: "a;rm"))
    #expect(!validateReadArgs(repo: "a/b;rm", path: "x"))
    #expect(!validateReadArgs(repo: "a b/c", path: "x"))
}

@Test func validateAcceptsNormal() {
    #expect(
        validateReadArgs(
            repo: "Graylog2/graylog2-server", path: "graylog2-server/src/main/java/Foo.java"))
    #expect(validateReadArgs(repo: "a/b", path: "/docs/My File.md"))
}

@Test func rejectsDotOwnerOrRepo() {
    for repo in ["../..", "a/..", "./b", "-x/y", "a/-y", "a/."] {
        #expect(parse(["--gh-read", repo, "x"]) == nil, "\(repo)")
        #expect(!validateReadArgs(repo: repo, path: "x"), "\(repo)")
    }
}

@Test func rejectsGluedOrUnknownDoubleDashModes() {
    #expect(parse(["--gh-read=a/b", "x"]) == nil)
    #expect(parse(["--gh-readx"]) == nil)
    #expect(parse(["--foo"]) == nil)
    #expect(parse(["-x"]) == nil)
    #expect(parse(["-NSDocumentRevisionsDebugMode", "YES"]) == .app)
    #expect(parse(["-ApplePersistenceIgnoreState", "YES"]) == .app)
}

@Test func rejectsURLMetacharacters() {
    for path in ["%2e%2e/x", "a?b", "a#b", "a@b", "./x", "x/.", "//x"] {
        #expect(parse(["--gh-read", "a/b", path]) == nil, "\(path)")
    }
    for ref in ["a&b=c", "a?b"] {
        #expect(parse(["--gh-read", "a/b", "x", ref]) == nil, "\(ref)")
    }
}

@Test func ghLookupModesParse() {
    #expect(parse(["--gh-pr", "Graylog2/graylog2-server", "252"]) == .ghPR(owner: "Graylog2", repo: "graylog2-server", number: 252))
    #expect(parse(["--gh-pr-diff", "a/b", "1"]) == .ghPRDiff(owner: "a", repo: "b", number: 1))
    #expect(parse(["--gh-issue", "a/b", "123456789"]) == .ghIssue(owner: "a", repo: "b", number: 123456789))
    #expect(parse(["--gh-search-issues", "repo:a/b is:open label:x"]) == .ghSearch(kind: .issues, query: "repo:a/b is:open label:x"))
    #expect(parse(["--gh-search-code", "Foo in:file repo:a/b"]) == .ghSearch(kind: .code, query: "Foo in:file repo:a/b"))
}

@Test func ghLookupModesRejectBadRepo() {
    for mode in ["--gh-pr", "--gh-pr-diff", "--gh-issue"] {
        for repo in ["x.invalid/a/b", "a", "a/b;rm", "-R/x", "../..", "a/-b", "https://x.invalid/a/b"] {
            #expect(parse([mode, repo, "1"]) == nil, "\(mode) \(repo)")
        }
    }
}

@Test func ghLookupModesRejectBadNumber() {
    for mode in ["--gh-pr", "--gh-pr-diff", "--gh-issue"] {
        for n in ["", "0", "-1", "+1", "1a", "1.0", "0x10", "1234567890", " 1", "١"] {
            #expect(parse([mode, "a/b", n]) == nil, "\(mode) \(n)")
        }
    }
}

@Test func ghLookupModesRejectExtraOrMissingArgs() {
    for mode in ["--gh-pr", "--gh-pr-diff", "--gh-issue"] {
        #expect(parse([mode]) == nil)
        #expect(parse([mode, "a/b"]) == nil)
        #expect(parse([mode, "a/b", "1", "--web"]) == nil)
        #expect(parse([mode, "a/b", "1", "-R", "x.invalid/a/b"]) == nil)
    }
    for mode in ["--gh-search-issues", "--gh-search-code"] {
        #expect(parse([mode]) == nil)
        #expect(parse([mode, "q", "--web"]) == nil)
        #expect(parse([mode, "q", "x"]) == nil)
    }
}

@Test func ghLookupModesRejectFlagLikeValues() {
    #expect(parse(["--gh-pr", "--web", "1"]) == nil)
    #expect(parse(["--gh-pr", "a/b", "--web"]) == nil)
    #expect(parse(["--gh-issue", "-R", "1"]) == nil)
    #expect(parse(["--gh-search-issues", "--web"]) == nil)
    #expect(parse(["--gh-search-code", "-R x.invalid/a/b"]) == nil)
}

@Test func ghSearchQueryLimits() {
    #expect(parse(["--gh-search-issues", ""]) == nil)
    #expect(parse(["--gh-search-issues", String(repeating: "a", count: 256)]) != nil)
    #expect(parse(["--gh-search-issues", String(repeating: "a", count: 257)]) == nil)
    for bad in ["a\nb", "a\tb", "a\u{0}b", "a\u{1b}[0m", "a\u{7f}", "a\u{85}b"] {
        #expect(parse(["--gh-search-code", bad]) == nil, "\(bad.debugDescription)")
    }
}

@Test func ghLookupModesRejectGluedForms() {
    #expect(parse(["--gh-pr=a/b", "1"]) == nil)
    #expect(parse(["--gh-pr=x"]) == nil)
    #expect(parse(["--gh-pr-diff=a/b", "1"]) == nil)
    #expect(parse(["--gh-issue=a/b", "1"]) == nil)
    #expect(parse(["--gh-search-issues=q"]) == nil)
    #expect(parse(["--gh-prx", "a/b", "1"]) == nil)
}
