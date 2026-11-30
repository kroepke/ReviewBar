import Foundation

public enum CommandMode: Equatable {
    case app
    case dump(summaries: Bool)
    case ghRead(owner: String, repo: String, path: String, ref: String?)
    case ask(owner: String, repo: String, number: Int, question: String, resume: Bool)
    case ghPR(owner: String, repo: String, number: Int)
    case ghPRDiff(owner: String, repo: String, number: Int)
    case ghIssue(owner: String, repo: String, number: Int)
    case ghSearch(kind: SearchKind, query: String)
}

public enum SearchKind: Equatable, Sendable {
    case issues
    case code
}

public struct CommandError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

/// Decides the mode from `args[1]` only (`args[0]` is the binary). Everything after the mode
/// is validated strictly; a later argument can never select another mode.
public func parseCommand(_ args: [String]) -> Result<CommandMode, CommandError> {
    guard args.count > 1 else { return .success(.app) }
    let rest = Array(args.dropFirst(2))
    switch args[1] {
    case "--dump":
        if rest.isEmpty { return .success(.dump(summaries: false)) }
        if rest == ["--summaries"] { return .success(.dump(summaries: true)) }
        return .failure(CommandError("usage: --dump [--summaries]"))
    case "--gh-read":
        let usage = CommandError("usage: --gh-read <owner>/<repo> <path> [<ref>]")
        guard rest.count == 2 || rest.count == 3 else { return .failure(usage) }
        guard let (owner, repo) = splitRepo(rest[0]) else {
            return .failure(CommandError("invalid repository (expected owner/repo)"))
        }
        guard let path = normalizedReadPath(rest[1]), validateReadArgs(repo: rest[0], path: rest[1]) else {
            return .failure(CommandError("invalid path"))
        }
        var ref: String?
        if rest.count == 3 {
            guard validRef(rest[2]) else { return .failure(CommandError("invalid ref")) }
            ref = rest[2]
        }
        return .success(.ghRead(owner: owner, repo: repo, path: path, ref: ref))
    case "--ask":
        let usage = CommandError("usage: --ask <owner>/<repo>#<number> <question> [--resume]")
        guard rest.count == 2 || rest.count == 3 else { return .failure(usage) }
        if rest.count == 3, rest[2] != "--resume" { return .failure(usage) }
        let target = rest[0].split(separator: "#", omittingEmptySubsequences: false)
        guard target.count == 2, let (owner, repo) = splitRepo(String(target[0])),
            let number = Int(target[1]), number > 0
        else { return .failure(usage) }
        guard !rest[1].isEmpty else { return .failure(usage) }
        return .success(
            .ask(owner: owner, repo: repo, number: number, question: rest[1], resume: rest.count == 3))
    case "--gh-pr", "--gh-pr-diff", "--gh-issue":
        let usage = CommandError("usage: \(args[1]) <owner>/<repo> <number>")
        guard rest.count == 2 else { return .failure(usage) }
        guard let (owner, repo) = splitRepo(rest[0]) else {
            return .failure(CommandError("invalid repository (expected owner/repo)"))
        }
        guard let number = parseNumber(rest[1]) else { return .failure(CommandError("invalid number")) }
        switch args[1] {
        case "--gh-pr": return .success(.ghPR(owner: owner, repo: repo, number: number))
        case "--gh-pr-diff": return .success(.ghPRDiff(owner: owner, repo: repo, number: number))
        default: return .success(.ghIssue(owner: owner, repo: repo, number: number))
        }
    case "--gh-search-issues", "--gh-search-code":
        guard rest.count == 1 else { return .failure(CommandError("usage: \(args[1]) \"<query>\"")) }
        guard validSearchQuery(rest[0]) else {
            return .failure(CommandError("invalid query (1-256 characters, no control characters, no leading -)"))
        }
        return .success(.ghSearch(kind: args[1] == "--gh-search-issues" ? .issues : .code, query: rest[0]))
    default:
        // Launch flags injected by macOS/Xcode (e.g. -NSDocumentRevisionsDebugMode) start the app.
        if args[1].wholeMatch(of: #/-[A-Z].*/#) != nil { return .success(.app) }
        return .failure(CommandError("unknown command: \(args[1])"))
    }
}

private let repoPart = #/^[A-Za-z0-9_.-]+$/#

private func splitRepo(_ s: String) -> (String, String)? {
    let parts = s.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2,
        parts.allSatisfy({ $0.wholeMatch(of: repoPart) != nil && $0 != "." && $0 != ".." && !$0.hasPrefix("-") })
    else { return nil }
    return (String(parts[0]), String(parts[1]))
}

/// 1-9 ASCII digits, not zero.
func parseNumber(_ s: String) -> Int? {
    guard s.wholeMatch(of: #/[0-9]{1,9}/#) != nil, let n = Int(s), n > 0 else { return nil }
    return n
}

/// 1-256 characters, no control characters, not flag-like.
func validSearchQuery(_ q: String) -> Bool {
    (1...256).contains(q.count) && !q.hasPrefix("-")
        && !q.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
}

func validRepo(owner: String, repo: String) -> Bool {
    splitRepo("\(owner)/\(repo)") != nil
}

func validRef(_ s: String) -> Bool {
    !s.hasPrefix("-") && s.wholeMatch(of: #/[A-Za-z0-9_.\/-]+/#) != nil
}

/// Strips one leading `/`. Returns nil if the result is empty, starts with `-`, has a character
/// outside `[A-Za-z0-9_./ -]`, or contains an empty, `.` or `..` segment (a lone `.` means repo root).
func normalizedReadPath(_ raw: String) -> String? {
    var path = raw
    if path.hasPrefix("/") { path.removeFirst() }
    guard !path.isEmpty, !path.hasPrefix("-") else { return nil }
    guard path.wholeMatch(of: #/[A-Za-z0-9_.\/ -]+/#) != nil else { return nil }
    if path == "." { return path }
    let segments = path.split(separator: "/", omittingEmptySubsequences: false)
    guard segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
    return path
}

public func validateReadArgs(repo: String, path: String) -> Bool {
    splitRepo(repo) != nil && normalizedReadPath(path) != nil
}
