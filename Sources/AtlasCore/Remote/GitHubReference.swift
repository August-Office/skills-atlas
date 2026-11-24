import Foundation

/// A public GitHub repository, optionally narrowed to a ref and a folder.
///
/// Accepted forms:
/// - `owner/repo`, `github.com/owner/repo`
/// - `https://github.com/owner/repo` (with or without `.git`)
/// - `https://github.com/owner/repo/tree/<ref>/<path>`
/// - `https://github.com/owner/repo/blob/<ref>/<path>/SKILL.md` (narrows to the skill's folder)
///
/// In `/tree/` and `/blob/` links the first segment after the keyword is taken as the ref. Branch
/// names containing `/` are ambiguous in GitHub URLs; use a commit SHA or a one-segment branch.
public struct GitHubReference: Hashable, Sendable, Codable {
    public let owner: String
    public let repo: String
    /// Branch, tag or commit. Nil means the repository's default branch (`HEAD`).
    public let ref: String?
    /// Folder inside the repository, without leading or trailing slashes. Empty for the root.
    public let path: String

    public init?(owner: String, repo: String, ref: String? = nil, path: String = "") {
        var repo = repo
        if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
        guard owner.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/) != nil,
              repo.wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil, repo != ".", repo != "..",
              ref.map(Self.isSafeRef) ?? true,
              let path = Self.normalizedPath(path)
        else { return nil }
        self.owner = owner
        self.repo = repo
        self.ref = ref
        self.path = path
    }

    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("github.com/") { text = "https://" + text }
        if !text.contains("://") {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { return nil }
            self.init(owner: parts[0], repo: parts[1])
            return
        }
        guard let components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              ["github.com", "www.github.com"].contains(components.host?.lowercased() ?? ""),
              components.user == nil, components.password == nil, components.port == nil
        else { return nil }
        let parts = components.path.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        guard parts.count >= 2 else { return nil }
        if parts.count == 2 {
            self.init(owner: parts[0], repo: parts[1])
            return
        }
        guard parts.count >= 4, ["tree", "blob"].contains(parts[2]) else { return nil }
        var path = Array(parts.dropFirst(4))
        if parts[2] == "blob" {
            guard path.last == "SKILL.md" else { return nil }
            path.removeLast()
        }
        self.init(owner: parts[0], repo: parts[1], ref: parts[3], path: path.joined(separator: "/"))
    }

    /// `github.com/owner/repo`, the provenance key Atlas uses for identity.
    public var provenanceKey: String { "github.com/" + (owner + "/" + repo).lowercased() }
    public var repositoryURL: URL { URL(string: "https://github.com/\(owner)/\(repo)")! }

    /// Browser link to the folder at `ref` (or the default branch).
    public func webURL(path: String? = nil, ref: String? = nil) -> URL {
        let folder = path ?? self.path
        let ref = ref ?? self.ref
        guard ref != nil || !folder.isEmpty else { return repositoryURL }
        return repositoryURL.appending(path: "tree/\(ref ?? "HEAD")" + (folder.isEmpty ? "" : "/" + folder))
    }

    static func isSafeRef(_ ref: String) -> Bool {
        !ref.isEmpty && ref.count <= 255 && !ref.hasPrefix("-") && !ref.contains("..")
            && ref.wholeMatch(of: /[A-Za-z0-9._\/-]+/) != nil
    }

    /// Strips slashes and rejects `.`/`..`/empty segments so a path can never leave the repository.
    static func normalizedPath(_ path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return "" }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else { return nil }
        return trimmed
    }
}
