import Foundation
import Testing
@testable import ReviewBarCore

/// Loads `Fixtures/<name>.json` from the test bundle.
func fixture(_ name: String) -> Data {
    let url = Bundle.module.resourceURL!
        .appendingPathComponent("Fixtures")
        .appendingPathComponent("\(name).json")
    return try! Data(contentsOf: url)
}

private func item(title: String, author: String = "alice", bot: Bool = false) -> InboxItem {
    InboxItem(
        id: "node", isPR: true, owner: "o", repo: "r", number: 1, title: title,
        url: URL(string: "https://github.com/o/r/pull/1")!, author: author, authorIsBot: bot,
        createdAt: Date(), updatedAt: Date(), body: "", additions: 0, deletions: 0, headOid: nil,
        comments: [], reviews: [], requestEvents: [], pendingTeamSlugs: [], sources: []
    )
}

@Test func mentionMatchesCaseInsensitive() {
    #expect(mentions("cc @graylog2/ARCHITECTURE please", handle: "@Graylog2/architecture"))
    #expect(mentions("@Graylog2/architecture.", handle: "@Graylog2/architecture"))
}
@Test func mentionRejectsLookalikes() {
    #expect(!mentions("cc @Graylog2/architecture-leads", handle: "@Graylog2/architecture"))
    #expect(!mentions("team Graylog2/architecture", handle: "@Graylog2/architecture"))
}
@Test func firstSentenceSkipsTemplateComments() {
    let body = "<!--- Provide a general summary -->\n\n## Description\n<!--- Describe -->\n\nThis PR introduces a `getFields()` method. More text."
    #expect(firstSentence(of: body) == "This PR introduces a `getFields()` method.")
}
@Test func firstSentenceEmpty() {
    #expect(firstSentence(of: "") == "No description.")
    #expect(firstSentence(of: "<!-- only a comment -->\n## Heading\n") == "No description.")
}
@Test func firstSentenceCapsLength() {
    #expect(firstSentence(of: String(repeating: "a", count: 400)).count <= 160)
}
@Test func dependencyBumpRule() {
    #expect(item(title: "Update x", author: "dependabot[bot]", bot: true).isDependencyBump)
    #expect(item(title: "Bump x from 1 to 2").isDependencyBump)
    #expect(item(title: "chore(deps): update y").isDependencyBump)
    #expect(!item(title: "Fix x").isDependencyBump)
}

@Test func answerMarkdownHasNoLinks() {
    let out = answerMarkdown("See [the docs](https://evil.example/x?d=1) and **this** and <https://a.example/b>.")
    #expect(!out.runs.contains { $0.link != nil })
    let text = String(out.characters)
    #expect(text == "See the docs (https://evil.example/x?d=1) and this and https://a.example/b.")
    #expect(out.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
}

@Test func answerMarkdownWithoutLinksIsUnchanged() {
    #expect(String(answerMarkdown("plain `code` text").characters) == "plain code text")
    #expect(String(answerMarkdown("[unclosed](").characters) == "[unclosed](")
    #expect(String(answerMarkdown("[**a** b](https://x.example)").characters) == "a b (https://x.example)")
}
