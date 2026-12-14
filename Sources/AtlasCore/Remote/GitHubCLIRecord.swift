import Foundation
import Yams

/// What GitHub CLI's `gh skill install` recorded about a copy.
///
/// gh keeps no install list for this. `InjectGitHubMetadata` (cli/cli `internal/skills/frontmatter`)
/// re-serialises the frontmatter with these keys in its `metadata` map:
/// - `github-repo`: `https://<host>/<owner>/<repo>`
/// - `github-repo-id`: the repository's immutable ID, when known
/// - `github-ref`: `refs/tags/<tag>`, `refs/heads/<branch>` or a commit SHA
/// - `github-tree-sha`: git tree SHA of the skill folder upstream
/// - `github-path`: the folder inside the repository
/// - `github-pinned`: only with `--pin`
///
/// Older installs had `github-owner` and `github-sha`, which a rewrite deletes. `gh skill install ./folder`
/// writes `local-path` instead. gh also records GitHub installs in `~/.agents/.skill-lock.json`, the
/// Skills CLI's lock, so a lock entry can be gh's own (`recorded(by:)`).
public struct GitHubCLIRecord: Sendable, Hashable {
    /// Lower-cased host, such as `github.com` or a `*.ghe.com` tenant. Nil for a local install.
    public let host: String?
    public let owner: String?
    public let repo: String?
    public let repoID: String?
    public let ref: String?
    public let tree: String?
    /// Folder inside the repository. Nil when unrecorded or unsafe.
    public let path: String?
    /// The tag or commit given to `--pin`.
    public let pinned: String?
    /// Source folder of a `gh skill install ./folder` copy.
    public let localPath: String?

    /// Every key gh writes or deletes when it injects GitHub metadata.
    static let keys = ["github-repo", "github-repo-id", "github-ref", "github-tree-sha", "github-path",
                       "github-pinned", "github-owner", "github-sha"]

    /// Nil unless the metadata has `github-repo` and a valid `github-tree-sha`, or `local-path`.
    public init?(metadata: [String: String]) {
        func value(_ key: String) -> String? {
            guard let text = metadata[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        if let repository = value("github-repo") {
            guard let tree = value("github-tree-sha")?.lowercased(), tree.wholeMatch(of: /[0-9a-f]{40}|[0-9a-f]{64}/) != nil,
                  let parsed = Self.repository(repository)
            else { return nil }
            host = parsed.host
            owner = parsed.owner
            repo = parsed.repo
            self.tree = tree
            repoID = value("github-repo-id").flatMap { $0.wholeMatch(of: /[1-9][0-9]{0,18}/) != nil ? $0 : nil }
            ref = value("github-ref").flatMap { $0.contains(where: \.isNewline) ? nil : $0 }
            path = value("github-path").flatMap { $0 == "." ? "" : GitHubReference.normalizedPath($0) }.flatMap { $0.isEmpty ? nil : $0 }
            pinned = value("github-pinned")
            localPath = nil
        } else if let local = value("local-path"), local.hasPrefix("/") {
            host = nil
            owner = nil
            repo = nil
            repoID = nil
            ref = nil
            tree = nil
            path = nil
            pinned = nil
            localPath = local
        } else {
            return nil
        }
    }

    /// `github-repo` as gh's `ParseRepoURL` reads it: a URL, `host/owner/repo` or `owner/repo`.
    static func repository(_ text: String) -> (host: String, owner: String, repo: String)? {
        var host = "github.com"
        var parts: [String]
        if text.contains("://") {
            guard let components = URLComponents(string: text), ["https", "http"].contains(components.scheme?.lowercased() ?? ""),
                  let name = components.host, !name.isEmpty, components.user == nil, components.password == nil
            else { return nil }
            host = components.port.map { "\(name):\($0)" } ?? name
            parts = components.path.split(separator: "/").map(String.init)
        } else {
            parts = text.split(separator: "/").map(String.init)
            if parts.count == 3 { host = parts.removeFirst() }
        }
        guard parts.count == 2 else { return nil }
        host = host.lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var repo = parts[1]
        if repo.lowercased().hasSuffix(".git") { repo.removeLast(4) }
        guard host.wholeMatch(of: /[a-z0-9.-]{1,253}(:[0-9]{1,5})?/) != nil,
              parts[0].wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/) != nil,
              repo.wholeMatch(of: /[A-Za-z0-9._-]{1,100}/) != nil, repo != ".", repo != ".."
        else { return nil }
        return (host, parts[0], repo)
    }

    public var isPinned: Bool { pinned != nil }

    /// The repository on github.com, narrowed to the recorded folder. Nil for other hosts, which
    /// Atlas can't check: its GitHub client only talks to api.github.com.
    public var github: GitHubReference? {
        guard host == "github.com", let owner, let repo else { return nil }
        return GitHubReference(owner: owner, repo: repo, path: path ?? "")
    }

    /// `https://<host>/<owner>/<repo>`, as gh writes `github-repo`.
    var repositoryURL: String? {
        guard let host, let owner, let repo else { return nil }
        return "https://\(host)/\(owner)/\(repo)"
    }

    /// Where the copy came from, for the scan's `origin`.
    var origin: String? {
        guard let repositoryURL else { return nil }
        guard let github else { return repositoryURL }
        return github.webURL(ref: ref.map(Self.shortRef)).absoluteString
    }

    /// `github.com/owner/repo`, the key Atlas receipts and the Skills CLI lock use. A repository on
    /// another host keeps its host, so `owner/repo` there stays a different source.
    var provenanceKey: String? {
        guard let host, let owner, let repo else { return nil }
        return "\(host)/\(owner)/\(repo)".lowercased()
    }

    /// gh writes the Skills CLI's global lock too. Its entry has the same repository, folder and tree.
    func recorded(by entry: SkillsCLILockEntry) -> Bool {
        guard host == "github.com", let owner, let repo, let tree, entry.sourceType == "github" else { return false }
        return entry.source.lowercased() == "\(owner)/\(repo)".lowercased()
            && entry.skillFolderHash?.lowercased() == tree
            && (path == nil || entry.sourceFolder == path)
    }

    /// `refs/heads/main` → `main`, as gh's `ShortRef`.
    static func shortRef(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/tags/"] where ref.hasPrefix(prefix) { return String(ref.dropFirst(prefix.count)) }
        return ref
    }
}

extension SkillLocation {
    /// What `gh skill install` wrote into this copy's SKILL.md. Personal and project copies only.
    public var gitHubCLI: GitHubCLIRecord? {
        scope == .personal || scope == .project ? GitHubCLIRecord(metadata: manifest.metadata) : nil
    }
}

/// Minimal text edits to the `metadata` block of a SKILL.md frontmatter.
///
/// gh rewrites the whole frontmatter when it installs; Atlas only adds, replaces or removes the lines
/// of the keys it changes, so comments, quoting, key order and nested maps stay as they were. Anything
/// it can't edit line by line (a flow map, an anchor, tabs, duplicate keys) returns nil.
enum GitHubCLIFrontmatter {
    struct Line {
        var text: String
        /// `\n`, `\r\n`, or empty for a last line without one.
        var end: String
    }

    static func lines(_ text: String) -> [Line] {
        var lines: [Line] = []
        var current: [UInt8] = []
        for byte in text.utf8 {
            if byte == 10 {
                let crlf = current.last == 13
                if crlf { current.removeLast() }
                lines.append(Line(text: String(decoding: current, as: UTF8.self), end: crlf ? "\r\n" : "\n"))
                current = []
            } else {
                current.append(byte)
            }
        }
        if !current.isEmpty { lines.append(Line(text: String(decoding: current, as: UTF8.self), end: "")) }
        return lines
    }

    static func joined(_ lines: [Line]) -> String { lines.map { $0.text + $0.end }.joined() }

    private static func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
    private static func isBlank(_ line: String) -> Bool { line.allSatisfy { $0 == " " || $0 == "\t" } }
    private static func isComment(_ line: String) -> Bool { line.drop { $0 == " " || $0 == "\t" }.hasPrefix("#") }

    /// The key a `key: value` line starts with (after its indentation), and what follows the colon.
    static func key(of line: Substring) -> (key: String, rest: Substring)? {
        if let quote = line.first, quote == "\"" || quote == "'" {
            let inner = line.dropFirst()
            guard let close = inner.firstIndex(of: quote) else { return nil }
            let key = inner[..<close]
            guard !key.contains("\\") else { return nil }
            let after = inner[inner.index(after: close)...].drop { $0 == " " }
            guard after.first == ":" else { return nil }
            return (String(key), after.dropFirst())
        }
        guard let first = line.first, !"-?[]{}&*!|>#%@`\"'".contains(first) else { return nil }
        var index = line.startIndex
        while let colon = line[index...].firstIndex(of: ":") {
            let next = line.index(after: colon)
            if next == line.endIndex || line[next] == " " || line[next] == "\t" {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                return key.isEmpty ? nil : (key, line[next...])
            }
            index = next
        }
        return nil
    }

    /// The frontmatter's line range (after the opening `---`, up to the closing one), or nil.
    static func frontmatter(_ lines: [Line]) -> Range<Int>? {
        guard let first = lines.first, isFrontmatterDelimiter(first.text), !first.end.isEmpty else { return nil }
        guard let close = lines.indices.dropFirst().first(where: { isFrontmatterDelimiter(lines[$0].text) }) else { return nil }
        return 1..<close
    }

    /// Where the `metadata` map sits.
    struct Block {
        /// The `metadata:` line.
        let line: Int
        /// Lines after it that belong to it, by indentation.
        let members: [Int]
        let childIndent: Int
        /// Each child key's lines: the key line and any more-indented lines under it.
        let entries: [String: ClosedRange<Int>]
    }

    enum Located {
        case none
        case block(Block)
    }

    /// Nil when the metadata can't be edited line by line.
    static func locate(_ lines: [Line], in range: Range<Int>) -> Located? {
        var found: [Int] = []
        for index in range where indent(lines[index].text) == 0 && !isBlank(lines[index].text) && !isComment(lines[index].text) {
            if key(of: lines[index].text[...])?.key == "metadata" { found.append(index) }
        }
        guard let line = found.first else { return found.isEmpty ? Located.none : nil }
        guard found.count == 1, let rest = key(of: lines[line].text[...])?.rest else { return nil }
        let value = rest.trimmingCharacters(in: .whitespaces)
        guard value.isEmpty || value.hasPrefix("#") else { return nil }

        var members: [Int] = []
        for index in (line + 1)..<range.upperBound {
            let text = lines[index].text
            if isBlank(text) { continue }
            // Tabs can't indent YAML.
            if text.hasPrefix("\t") { return nil }
            if indent(text) == 0 {
                if isComment(text) { continue }
                break
            }
            members.append(index)
        }
        // Tabs can't indent YAML, and a tab before the first key makes the structure unclear.
        guard members.allSatisfy({ !lines[$0].text.prefix(while: { $0 == " " || $0 == "\t" }).contains("\t") }) else { return nil }
        let content = members.filter { !isComment(lines[$0].text) }
        let childIndent = content.first.map { indent(lines[$0].text) } ?? 2
        guard content.allSatisfy({ indent(lines[$0].text) >= childIndent }) else { return nil }

        var entries: [String: ClosedRange<Int>] = [:]
        var current: (key: String, start: Int, end: Int)?
        func close() {
            if let current { entries[current.key] = current.start...current.end }
        }
        for index in members {
            let text = lines[index].text
            let depth = indent(text)
            if depth > childIndent {
                current?.end = index
            } else if !isComment(text) {
                guard let parsed = key(of: text.dropFirst(depth)) else { return nil }
                close()
                // A key written twice can't be edited safely.
                guard entries[parsed.key] == nil else { return nil }
                current = (parsed.key, index, index)
            }
        }
        close()
        return .block(Block(line: line, members: members, childIndent: childIndent, entries: entries))
    }

    /// A YAML double-quoted string, or nil for text that doesn't belong on one line.
    static func quoted(_ value: String) -> String? {
        guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Sets `values` (in order, new keys at the end of the map) and removes `removing` in the
    /// `metadata` map. Everything else keeps its bytes. Nil when the text can't be edited safely.
    ///
    /// The result is read back before it's returned: its body must be the original body, and its
    /// frontmatter must parse to the original values with only those metadata keys changed. A layout
    /// the line edits misjudge (an indented root map, a sequence at the key's indent, lone carriage
    /// returns) is refused, not written.
    static func rewriting(_ text: String, set values: [(key: String, value: String)], removing: Set<String> = []) -> String? {
        // A byte order mark stays first, ahead of any frontmatter added.
        let bom = text.hasPrefix("\u{FEFF}") ? "\u{FEFF}" : ""
        let text = bom.isEmpty ? text : String(text.dropFirst())
        guard let edited = editedLines(text, set: values, removing: removing) else { return nil }
        if edited == text { return bom + text }
        guard keepsEverythingElse(original: text, edited: edited, set: values, removing: removing) else { return nil }
        return bom + edited
    }

    /// True when `edited` has the body of `original` and the same frontmatter values, apart from the
    /// metadata keys set and removed.
    static func keepsEverythingElse(
        original: String, edited: String, set values: [(key: String, value: String)], removing: Set<String>
    ) -> Bool {
        let before = ManifestDocument(original), after = ManifestDocument(edited)
        guard let frontmatter = after.frontmatter else { return false }
        // Without frontmatter, the whole original text becomes the body.
        let body = before.frontmatter == nil ? original[...] : before.body
        guard after.body.utf8.elementsEqual(body.utf8),
              var expected = Self.values(String(before.frontmatter ?? "")),
              var actual = Self.values(String(frontmatter))
        else { return false }
        func metadata(_ fields: [String: Any]) -> [String: Any]? {
            switch fields["metadata"] {
            case nil, is NSNull: [:]
            case let map as [String: Any]: map
            default: nil
            }
        }
        guard var map = metadata(expected), let edits = metadata(actual) else { return false }
        for key in removing { map[key] = nil }
        for (key, value) in values { map[key] = value }
        expected["metadata"] = map
        actual["metadata"] = edits
        return equal(expected, actual)
    }

    private static func editedLines(_ text: String, set values: [(key: String, value: String)], removing: Set<String>) -> String? {
        let source = lines(text)
        let newline = source.first.map { $0.end.isEmpty ? "\n" : $0.end } ?? "\n"
        var rendered: [String: String] = [:]
        for (key, value) in values {
            guard let value = quoted(value) else { return nil }
            rendered[key] = "\(key): \(value)"
        }
        guard let range = frontmatter(source) else {
            // An opening `---` without a closing one isn't a file Atlas should guess at.
            if let first = source.first, isFrontmatterDelimiter(first.text) { return nil }
            // No frontmatter: gh would create one holding only the metadata.
            guard !values.isEmpty else { return text }
            let entries = values.map { "  " + rendered[$0.key]! + "\n" }.joined()
            return "---\nmetadata:\n" + entries + "---\n" + text
        }
        guard let located = locate(source, in: range) else { return nil }
        switch located {
        case .none:
            guard !values.isEmpty else { return text }
            var output = source
            let block = [Line(text: "metadata:", end: newline)] + values.map { Line(text: "  " + rendered[$0.key]!, end: newline) }
            output.insert(contentsOf: block, at: range.upperBound)
            return joined(output)
        case .block(let block):
            let pad = String(repeating: " ", count: block.childIndent)
            var replaced: [Int: String] = [:]
            var skipped = Set<Int>()
            for key in removing.union(values.map(\.key)) {
                guard let span = block.entries[key] else { continue }
                skipped.formUnion(span)
                if let line = rendered[key] { replaced[span.lowerBound] = pad + line }
            }
            let added = values.filter { block.entries[$0.key] == nil }.map { pad + rendered[$0.key]! }
            let anchor = block.members.last ?? block.line
            var output: [Line] = []
            for (index, line) in source.enumerated() {
                if let text = replaced[index] {
                    output.append(Line(text: text, end: line.end))
                } else if !skipped.contains(index) {
                    output.append(line)
                }
                if index == anchor {
                    output += added.map { Line(text: $0, end: newline) }
                }
            }
            return joined(output)
        }
    }

    /// The text without the keys gh injects, and without a `metadata:` line left empty by that.
    /// Undoes `rewriting` when it only added lines. Nil when the text can't be edited safely.
    static func stripped(_ text: String) -> String? {
        let source = lines(text)
        guard let range = frontmatter(source) else { return text }
        guard let located = locate(source, in: range) else { return nil }
        guard case .block(let block) = located else { return text }
        var skipped = Set<Int>()
        for key in GitHubCLIRecord.keys { if let span = block.entries[key] { skipped.formUnion(span) } }
        let metadataLine = source[block.line].text
        let hasComment = key(of: metadataLine[...])?.rest.contains("#") ?? false
        if !hasComment, block.members.allSatisfy(skipped.contains) { skipped.insert(block.line) }
        return joined(source.enumerated().filter { !skipped.contains($0.offset) }.map(\.element))
    }
}
