import Foundation
import Testing

@testable import ReviewBarCore

@Test func contentsPathEncodesSegments() {
    #expect(
        contentsRequestPath(owner: "a", repo: "b", path: "docs/My File.md")
            == "/repos/a/b/contents/docs/My%20File.md")
    #expect(contentsRequestPath(owner: "a", repo: "b", path: ".") == "/repos/a/b/contents")
    #expect(contentsRequestPath(owner: "a", repo: "b", path: "/x") == "/repos/a/b/contents/x")
    #expect(contentsRequestPath(owner: "a", repo: "b", path: "../x") == nil)
    #expect(contentsRequestPath(owner: "a/b", repo: "c", path: "x") == nil)
}

@Test func contentsRefusesBadArgumentsWithoutRequest() async {
    let api = GitHubAPI()
    await #expect(throws: ReadError.self) {
        _ = try await api.contents(owner: "a", repo: "b", path: "../x", ref: nil)
    }
    await #expect(throws: ReadError.self) {
        _ = try await api.contents(owner: "a", repo: "b", path: "x", ref: "--dump")
    }
}

private func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }

@Test func formatFileDecodesBase64WithNewlines() throws {
    let b64 = Data("hello world".utf8).base64EncodedString()
    let split = String(b64.prefix(4)) + "\n" + String(b64.dropFirst(4)) + "\n"
    let out = try formatContents(json(["type": "file", "encoding": "base64", "content": split]))
    #expect(out == "hello world")
}

@Test func formatBinaryFile() throws {
    let b64 = Data([0xff, 0xfe, 0x00, 0x80]).base64EncodedString()
    let out = try formatContents(json(["type": "file", "encoding": "base64", "content": b64]))
    #expect(out == "[binary file, 4 bytes]")
}

@Test func formatDirectoryAndLinks() throws {
    let dir = try formatContents(json([["type": "dir", "name": "src"], ["type": "file", "name": "a.md"]]))
    #expect(dir == "dir src\nfile a.md")
    #expect(try formatContents(json(["type": "symlink", "target": "../x"])) == "symlink ../x")
    #expect(try formatContents(json(["type": "submodule", "sha": "abc"])) == "submodule abc")
}

@Test func formatTruncatesAt200KB() throws {
    let big = String(repeating: "é", count: 150_000)  // 300 KB
    let b64 = Data(big.utf8).base64EncodedString()
    let out = try formatContents(json(["type": "file", "encoding": "base64", "content": b64]))
    #expect(out.hasSuffix("\n[truncated]"))
    #expect(out.utf8.count <= 200 * 1024 + "\n[truncated]".utf8.count)
    #expect(!out.contains("\u{FFFD}"))
}

@Test func formatRejectsUnreadableFile() {
    #expect(throws: ReadError.self) {
        _ = try formatContents(json(["type": "file", "encoding": "none", "content": ""]))
    }
}
