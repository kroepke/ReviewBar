import Foundation

// Plain-text formatting for the read-only lookups Ask Claude uses (`--gh-pr`, `--gh-pr-diff`,
// `--gh-issue`, `--gh-search-issues`, `--gh-search-code`). Every output is capped at 200 KB.

private func object(_ data: Data) throws -> [String: Any] {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw ReadError.unsupported("unexpected response")
    }
    return obj
}

private func array(_ data: Data) throws -> [[String: Any]] {
    guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
        throw ReadError.unsupported("unexpected response")
    }
    return arr
}

private func login(_ obj: [String: Any]) -> String {
    (obj["user"] as? [String: Any])?["login"] as? String ?? "ghost"
}

private func int(_ value: Any?) -> Int { (value as? NSNumber)?.intValue ?? 0 }

/// GET pulls/n plus the first page of pulls/n/files.
public func formatPull(_ pr: Data, files: Data) throws -> String {
    let p = try object(pr)
    var state = p["state"] as? String ?? "?"
    if p["merged"] as? Bool == true { state += " (merged)" } else if p["draft"] as? Bool == true { state += " (draft)" }
    let base = (p["base"] as? [String: Any])?["ref"] as? String ?? "?"
    let head = p["head"] as? [String: Any]
    var lines = [
        "title: \(p["title"] as? String ?? "")",
        "state: \(state)",
        "author: \(login(p))",
        "base ← head: \(base) ← \(head?["ref"] as? String ?? "?")",
        "head SHA: \(head?["sha"] as? String ?? "?")",
        "+\(int(p["additions"])) −\(int(p["deletions"])), \(int(p["changed_files"])) changed files",
        "body:",
        p["body"] as? String ?? "",
        "",
        "files:",
    ]
    for f in try array(files) {
        lines.append(
            "\(f["status"] as? String ?? "?") \(f["filename"] as? String ?? "?") (+\(int(f["additions"])) −\(int(f["deletions"])))")
    }
    return truncateOutput(lines.joined(separator: "\n"))
}

/// GET issues/n plus issues/n/comments.
public func formatIssue(_ issue: Data, comments: Data) throws -> String {
    let i = try object(issue)
    var lines = [
        "title: \(i["title"] as? String ?? "")",
        "state: \(i["state"] as? String ?? "?")",
        "author: \(login(i))",
        "body:",
        i["body"] as? String ?? "",
    ]
    let list = try array(comments)
    if !list.isEmpty {
        lines += ["", "comments:"]
        for c in list {
            lines.append("\(login(c)) \(c["created_at"] as? String ?? "?"):")
            lines.append(c["body"] as? String ?? "")
        }
    }
    return truncateOutput(lines.joined(separator: "\n"))
}

let searchResultLimit = 20

/// GET search/issues (`repo#n title`) or search/code (`repo path`), at most 20 lines.
public func formatSearch(_ data: Data, kind: SearchKind) throws -> String {
    guard let items = try object(data)["items"] as? [[String: Any]] else {
        throw ReadError.unsupported("unexpected response")
    }
    let lines = items.prefix(searchResultLimit).map { item -> String in
        switch kind {
        case .issues:
            let url = item["repository_url"] as? String ?? ""
            let repo = url.components(separatedBy: "/repos/").last ?? "?"
            return "\(repo)#\(int(item["number"])) \(item["title"] as? String ?? "")"
        case .code:
            let repo = (item["repository"] as? [String: Any])?["full_name"] as? String ?? "?"
            return "\(repo) \(item["path"] as? String ?? "?")"
        }
    }
    return lines.isEmpty ? "no results" : truncateOutput(lines.joined(separator: "\n"))
}
