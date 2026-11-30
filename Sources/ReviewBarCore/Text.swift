import Foundation

/// True if `text` contains `handle` (e.g. "@Graylog2/architecture"), ignoring case,
/// and the handle is not immediately followed by a handle character (`[A-Za-z0-9_-]`).
public func mentions(_ text: String, handle: String) -> Bool {
    guard !handle.isEmpty else { return false }
    var searchRange = text.startIndex..<text.endIndex
    while let found = text.range(of: handle, options: .caseInsensitive, range: searchRange) {
        if found.upperBound == text.endIndex || !isHandleCharacter(text[found.upperBound]) {
            return true
        }
        searchRange = found.upperBound..<text.endIndex
    }
    return false
}

private func isHandleCharacter(_ c: Character) -> Bool {
    guard c.isASCII else { return false }
    return c.isLetter || c.isNumber || c == "_" || c == "-"
}

/// First real sentence of a PR/issue body: HTML comments and Markdown headings are
/// skipped, whitespace collapsed, capped at 160 characters.
public func firstSentence(of body: String) -> String {
    let empty = "No description."
    let maxLength = 160

    let withoutComments = body.replacingOccurrences(
        of: "<!--[\\s\\S]*?-->", with: "", options: .regularExpression)
    let text = withoutComments
        .split(separator: "\n", omittingEmptySubsequences: true)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        .joined(separator: " ")
        .split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
    guard !text.isEmpty else { return empty }

    var sentence = text
    if let end = text.range(of: ". ") {
        sentence = String(text[..<end.lowerBound]) + "."
    }
    if sentence.count > maxLength {
        sentence = String(sentence.prefix(maxLength - 1)) + "…"
    }
    return sentence
}

extension Date {
    /// "4m", "3h", "12d"
    public var shortAge: String {
        let s = Date().timeIntervalSince(self)
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(Int(s / 60))m"
        case ..<86_400: return "\(Int(s / 3600))h"
        default: return "\(Int(s / 86_400))d"
        }
    }
}

/// Inline Markdown for an Ask answer with every link made inert: the link text stays, followed by
/// the URL as plain text when it differs, so a planted link is never one click away.
public func answerMarkdown(_ markdown: String) -> AttributedString {
    guard var attributed = try? AttributedString(
        markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    else { return AttributedString(markdown) }
    let linked = attributed.runs[\.link].compactMap { link, range in link.map { (range, $0) } }
    for (range, url) in linked.reversed() {
        let label = String(attributed[range].characters)
        attributed[range].link = nil
        if label != url.absoluteString {
            attributed.insert(AttributedString(" (\(url.absoluteString))"), at: range.upperBound)
        }
    }
    return attributed
}
