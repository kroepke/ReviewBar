import Foundation

public enum ReadError: Error, LocalizedError {
    case invalidArguments
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .invalidArguments: return "invalid arguments"
        case .unsupported(let why): return why
        }
    }
}

let readOutputLimit = 200 * 1024

/// Request path (percent-encoded per segment) for the contents endpoint, or nil if any
/// argument fails validation. A path of `.` addresses the repo root.
func contentsRequestPath(owner: String, repo: String, path: String) -> String? {
    guard validateReadArgs(repo: "\(owner)/\(repo)", path: path),
        let normalized = normalizedReadPath(path)
    else { return nil }
    var encoded = ""
    if normalized != "." {
        var parts: [String] = []
        for segment in normalized.split(separator: "/", omittingEmptySubsequences: false) {
            guard let e = String(segment).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
            else { return nil }
            parts.append(e)
        }
        encoded = "/" + parts.joined(separator: "/")
    }
    return "/repos/\(owner)/\(repo)/contents\(encoded)"
}

/// Turns a contents-API response into printable text, capped at 200 KB.
public func formatContents(_ data: Data) throws -> String {
    let json = try JSONSerialization.jsonObject(with: data)
    let text: String
    if let entries = json as? [[String: Any]] {
        text = entries.map { "\($0["type"] as? String ?? "?") \($0["name"] as? String ?? "?")" }
            .joined(separator: "\n")
    } else if let obj = json as? [String: Any] {
        let type = obj["type"] as? String ?? "?"
        switch type {
        case "file":
            guard obj["encoding"] as? String == "base64", let b64 = obj["content"] as? String,
                let bytes = Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
            else { throw ReadError.unsupported("file content unavailable (too large for the contents API?)") }
            guard let s = String(data: bytes, encoding: .utf8) else {
                return "[binary file, \(bytes.count) bytes]"
            }
            text = s
        case "symlink":
            text = "symlink \(obj["target"] as? String ?? "?")"
        case "submodule":
            text = "submodule \(obj["sha"] as? String ?? "?")"
        default:
            text = "\(type) \(obj["name"] as? String ?? "?")"
        }
    } else {
        throw ReadError.unsupported("unexpected response")
    }
    return truncateOutput(text)
}

func truncateOutput(_ text: String, limit: Int = readOutputLimit) -> String {
    var bytes = Array(text.utf8)
    guard bytes.count > limit else { return text }
    bytes = Array(bytes.prefix(limit))
    while !bytes.isEmpty, String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]) == nil {
        bytes.removeLast()
    }
    return String(decoding: bytes, as: UTF8.self) + "\n[truncated]"
}
