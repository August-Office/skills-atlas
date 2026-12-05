import CryptoKit
import Foundation

/// One skill recorded by the `skills` CLI (vercel-labs/skills).
///
/// - Global lock `~/.agents/.skill-lock.json` (or `$XDG_STATE_HOME/skills/.skill-lock.json`), version 3.
///   `skillFolderHash` is the git tree SHA of the skill folder for GitHub sources. Since skills 1.10.0
///   the CLI migrates version 1 and 2 locks on read instead of discarding them, and so does Atlas:
///   those entries keep their source, path and dates and have no folder hash.
/// - Project lock `<project>/skills-lock.json`, version 1 or 2. Timestamp-free; `computedHash` is the
///   CLI's SHA-256 over the installed files.
public struct SkillsCLILockEntry: Sendable, Hashable {
    public enum Scope: String, Sendable { case global, project }

    public let name: String
    public let scope: Scope
    /// Where the CLI installs this skill: `~/.agents/skills/<name>` or `<project>/.agents/skills/<name>`.
    public let folder: URL
    public let source: String
    public let sourceType: String
    public let sourceURL: String?
    public let ref: String?
    public let commit: String?
    /// Path to SKILL.md inside the source, such as `skills/pdf/SKILL.md`.
    public let skillPath: String?
    /// The original name when installed with `--rename`.
    public let skillName: String?
    public let skillFolderHash: String?
    public let computedHash: String?
    /// npm package version, for `node_modules` sources only.
    public let version: String?
    public let installedAt: Date?
    public let updatedAt: Date?
    /// The lock file's version. A global entry from version 1 or 2 has no `skillFolderHash`.
    public let lockVersion: Int
    /// The site address a well-known skill was installed from (global lock only).
    public let sourceBaseURL: String?
    /// For a well-known skill: the digest the site's index listed when the CLI installed it.
    public let wellKnownDigest: String?
    /// Global lock only.
    public let pluginName: String?
    /// Project lock only: the package that asked for the skill, `.` for the project itself.
    public let via: String?
    public let subagents: [String]?
    public let eveHash: String?

    /// The name the skill has upstream: `skillName` after `add --rename`, else the lock key.
    public var upstreamName: String { skillName ?? name }

    /// The folder inside the source repository.
    public var sourceFolder: String? {
        guard let skillPath else { return nil }
        let folder = (skillPath as NSString).deletingLastPathComponent
        return GitHubReference.normalizedPath(folder)
    }

    public var provenance: ProvenanceRecord {
        let isGitHub = sourceType == "github" && source.split(separator: "/").count == 2
        let tree = skillFolderHash.flatMap { $0.wholeMatch(of: /[0-9a-f]{40}/) != nil ? $0 : nil }
        return ProvenanceRecord(
            kind: .skillsCLI,
            repository: isGitHub ? "https://github.com/\(source)" : sourceURL.map(GitSource.redacted) ?? source,
            path: sourceFolder, ref: ref, commit: commit, tree: tree, version: version,
            contentHash: computedHash.flatMap { $0.isEmpty ? nil : "sha256:" + $0 }
        )
    }
}

enum SkillsCLILock {
    private struct File: Decodable {
        let version: Int
        let skills: [String: Lossy]
    }

    /// One damaged entry is skipped without losing the rest of the lock.
    private struct Lossy: Decodable {
        let entry: Entry?
        init(from decoder: any Decoder) { entry = try? Entry(from: decoder) }
    }

    private struct Entry: Decodable {
        let source: String
        let sourceType: String?
        let sourceUrl: String?
        let ref: String?
        let commit: String?
        let skillPath: String?
        let skillName: String?
        let skillFolderHash: String?
        let computedHash: String?
        let version: String?
        let installedAt: String?
        let updatedAt: String?
        let sourceBaseUrl: String?
        let wellKnownDigest: String?
        let pluginName: String?
        let via: String?
        let subagents: [String]?
        let eveHash: String?
    }

    static func read(_ url: URL, installRoot: URL, scope: SkillsCLILockEntry.Scope) -> [SkillsCLILockEntry] {
        guard let data = readSmallFile(url, limit: 2 * 1024 * 1024) else { return [] }
        return parse(data, installRoot: installRoot, scope: scope)
    }

    static func parse(_ data: Data, installRoot: URL, scope: SkillsCLILockEntry.Scope) -> [SkillsCLILockEntry] {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return [] }
        // The CLI reads any global version: older ones are migrated, newer ones used as they are.
        if scope == .project { guard (1...2).contains(file.version) else { return [] } }
        func date(_ text: String?) -> Date? {
            text.flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }
                ?? text.flatMap { try? Date($0, strategy: .iso8601) }
        }
        return file.skills.compactMap { name, lossy in
            guard let entry = lossy.entry, isInstallableSkillName(name) || name.wholeMatch(of: /[A-Za-z0-9._-]{1,128}/) != nil, !name.hasPrefix(".")
            else { return nil }
            return SkillsCLILockEntry(
                name: name, scope: scope, folder: installRoot.appending(path: name, directoryHint: .isDirectory),
                source: entry.source, sourceType: entry.sourceType ?? "", sourceURL: entry.sourceUrl, ref: entry.ref,
                commit: entry.commit, skillPath: entry.skillPath, skillName: entry.skillName,
                skillFolderHash: entry.skillFolderHash, computedHash: entry.computedHash, version: entry.version,
                installedAt: date(entry.installedAt), updatedAt: date(entry.updatedAt), lockVersion: file.version,
                sourceBaseURL: entry.sourceBaseUrl, wellKnownDigest: entry.wellKnownDigest, pluginName: entry.pluginName,
                via: entry.via, subagents: entry.subagents, eveHash: entry.eveHash
            )
        }.sorted { $0.name < $1.name }
    }

    /// Port of the CLI's `hashSkillFiles` (`src/skill-hash.ts`): SHA-256 over
    /// `path NUL length NUL content` for every file in UTF-8 path order. Files named `metadata.json`
    /// and folders `.git`, `__pycache__`, `__pypackages__` are skipped; text files (no NUL byte) have
    /// CRLF normalised to LF first. Links are followed only while they stay inside the folder.
    static func computedHash(of folder: URL) throws -> String {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let skippedFolders: Set<String> = [".git", "__pycache__", "__pypackages__"]
        var files: [(path: String, url: URL)] = []
        func walk(_ directory: URL, relative: String, depth: Int) throws {
            guard depth < 32 else { return }
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) {
                let url = directory.appending(path: name)
                let path = relative.isEmpty ? name : relative + "/" + name
                let resolved = url.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else { continue }
                let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
                if values?.isDirectory == true {
                    if !skippedFolders.contains(name) { try walk(url, relative: path, depth: depth + 1) }
                } else if values?.isRegularFile == true, name != "metadata.json" {
                    // Reading a FIFO or socket would block the library forever.
                    files.append((path, resolved))
                }
            }
        }
        try walk(root, relative: "", depth: 0)
        files.sort { Array($0.path.utf8).lexicographicallyPrecedes(Array($1.path.utf8)) }
        var hasher = SHA256()
        for file in files {
            var content = try Data(contentsOf: file.url)
            if !content.contains(0) {
                content = Data(String(decoding: content, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").utf8)
            }
            hasher.update(data: Data("\(file.path)\0\(content.count)\0".utf8))
            hasher.update(data: content)
        }
        return hasher.finalize().hex
    }
}

extension Library {
    /// Skills recorded in the `skills` CLI's global lock and, when given, the project's lock.
    public func skillsCLIEntries(project: URL? = nil) -> [SkillsCLILockEntry] {
        var entries = SkillsCLILock.read(discovery.globalSkillLock, installRoot: discovery.home.appending(path: ".agents/skills"),
                                         scope: .global)
        if let project {
            entries += SkillsCLILock.read(project.appending(path: "skills-lock.json"),
                                          installRoot: project.appending(path: ".agents/skills"), scope: .project)
        }
        return entries
    }

    /// Whether the files on disk still match what the CLI recorded, checked offline. Nil when the lock
    /// has no usable hash or the folder is missing.
    public func skillsCLIHasLocalModifications(_ entry: SkillsCLILockEntry) -> Bool? {
        guard exists(entry.folder) else { return nil }
        if let tree = entry.provenance.tree, let local = try? GitHash.tree(of: entry.folder) {
            return local != tree
        }
        if let hash = entry.computedHash, !hash.isEmpty, let local = try? SkillsCLILock.computedHash(of: entry.folder) {
            return local != hash
        }
        return nil
    }
}
