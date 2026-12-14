import CryptoKit
import Foundation
import Yams

public struct SkillManifest: Equatable, Sendable {
    public let name: String
    public let description: String
    /// A name credited in the skill’s frontmatter or opening byline.
    public let author: String?
    public let metadata: [String: String]
    let digest: SHA256Digest
    public let warning: String?
    public let invocation: SkillInvocation

    public var version: String? { metadata["version"] }

    static func read(_ url: URL, fallback: String) throws -> Self {
        try read(Data(contentsOf: url), fallback: fallback)
    }

    static func read(_ data: Data, fallback: String) throws -> Self {
        let document = try ManifestDocument(data)
        let root = try? Yams.compose(yaml: String(document.frontmatter ?? ""))
        let parsed = root.flatMap(SafeYAML.construct) as? [String: Any]
        // Keep scalars as written: `version: 1.10` must not become "1.1".
        let raw = root?.mapping
        let name = (parsed?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = (parsed?["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var metadata: [String: String] = [:]
        let rawMetadata = raw?["metadata"]?.mapping
        for (key, value) in parsed?["metadata"] as? [String: Any] ?? [:] {
            if let value = rawMetadata?[key]?.scalar?.string ?? scalar(value) { metadata[key] = value }
        }
        for key in ["author", "version", "license", "compatibility", "allowed-tools", "model", "source"] + Self.publicationDateKeys + Self.updateDateKeys {
            if let value = raw?[key]?.scalar?.string ?? scalar(parsed?[key]) { metadata[key] = value }
            else if let list = raw?[key]?.sequence?.compactMap(\.scalar?.string), !list.isEmpty {
                metadata[key] = list.joined(separator: ", ")
            }
        }
        return Self(
            name: name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback,
            description: description ?? "",
            author: declaredAuthor(in: parsed) ?? openingByline(in: document.body),
            metadata: metadata,
            digest: SHA256.hash(data: data),
            warning: name?.isEmpty != false || description?.isEmpty != false
                ? "Add a name and description to SKILL.md." : nil,
            invocation: SkillInvocation(
                disableModelInvocation: SkillInvocation.flag(parsed?["disable-model-invocation"]) ?? false,
                userInvocable: SkillInvocation.flag(parsed?["user-invocable"]) ?? true
            )
        )
    }

    private static func declaredAuthor(in fields: [String: Any]?) -> String? {
        func name(_ value: Any) -> String? {
            let text = (value as? String) ?? ((value as? [String: Any])?["name"] as? String)
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        for section in [fields, fields?["metadata"] as? [String: Any]] {
            for key in ["author", "authors"] {
                guard let value = section?[key] else { continue }
                let names = (value as? [Any] ?? [value]).compactMap(name)
                if !names.isEmpty { return names.joined(separator: ", ") }
            }
        }
        return nil
    }

    /// Only consider an explicit byline at the start, optionally following the page title.
    private static func openingByline(in body: Substring) -> String? {
        var lines = body.split(maxSplits: 8, whereSeparator: \.isNewline).makeIterator()
        func nextLine() -> String? {
            while let row = lines.next() {
                let text = row.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { return text }
            }
            return nil
        }
        var first = nextLine()
        if first?.hasPrefix("# ") == true { first = nextLine() }
        guard var line = first, line.count <= 160 else { return nil }
        let emphasized = line.hasPrefix("**") && line.hasSuffix("**") && line.count > 4
        if emphasized { line = String(line.dropFirst(2).dropLast(2)) }
        let prefixes = ["By ", "Author: ", "Authors: "]
        guard let prefix = prefixes.first(where: { line.hasPrefix($0) }) else { return nil }
        let credit = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        if let link = credit.wholeMatch(of: /\[([^\]]+)\]\(https?:\/\/[^)]+\)/) {
            return String(link.1)
        }
        // A plain opening sentence such as “By default, …” is not an author credit.
        if prefix == "By " {
            guard emphasized, credit.first?.isUppercase == true || credit.hasPrefix("@"),
                  !credit.hasSuffix("."), !credit.hasSuffix("!") else { return nil }
        }
        return credit.isEmpty ? nil : credit
    }

    private static func scalar(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }
}

public struct SkillInstructions: Sendable {
    public let frontmatter: String
    public let body: String

    /// Markdown for the editor preview, including any indentation significant to Markdown.
    public static func markdownBody(in text: String) -> String {
        String(ManifestDocument(text).body)
    }

    static func read(_ data: Data) throws -> Self {
        let document = try ManifestDocument(data)
        return Self(
            frontmatter: document.frontmatter?.trimmingCharacters(in: .newlines) ?? "",
            body: document.body.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

/// A `---` line, as agents and the health check read it: trailing spaces, tabs or a carriage return
/// are allowed, and so is a byte order mark before the opening line.
func isFrontmatterDelimiter<Line: StringProtocol>(_ line: Line) -> Bool {
    let line = line.hasPrefix("\u{FEFF}") ? line.dropFirst() : line[...]
    return line.hasPrefix("---") && line.dropFirst(3).allSatisfy { $0 == " " || $0 == "\t" || $0 == "\r" }
}

struct ManifestDocument {
    /// Nil if there is no complete settings block. A closed, empty block has an empty substring.
    let frontmatter: Substring?
    let body: Substring

    init(_ data: Data) throws {
        guard let source = String(data: data, encoding: .utf8) else {
            throw AtlasError("Save SKILL.md as UTF-8 text and try again.")
        }
        self.init(source)
    }

    init(_ source: String) {
        let isDelimiter: (Substring) -> Bool = isFrontmatterDelimiter
        if let opening = source.firstIndex(where: \.isNewline), isDelimiter(source[..<opening]) {
            let start = source.index(after: opening)
            var line = start
            while let newline = source[line...].firstIndex(where: \.isNewline) {
                if isDelimiter(source[line..<newline]) {
                    frontmatter = source[start..<line]
                    body = source[source.index(after: newline)...]
                    return
                }
                line = source.index(after: newline)
            }
            if isDelimiter(source[line...]) {
                frontmatter = source[start..<line]
                body = ""
                return
            }
        }
        frontmatter = nil
        body = source[...]
    }
}

public enum SkillScope: String, Hashable, Codable, Sendable {
    case personal = "Personal"
    case project = "Project"
    case account = "Account-synced"
    case builtIn = "Built-in"
    case plugin = "Plugin"
    case cache = "Plugin cache"
}

public enum SkillRemovalKind: String, Equatable, Sendable, Codable {
    case folder, link
}

/// What Atlas can say about whether an agent will load a copy. Atlas only claims what it can check:
/// a folder an agent scans is `available`, never "loaded".
public enum SkillAvailability: String, Sendable {
    /// In a folder the agent scans. Agent settings or project trust may still hide it.
    case available
    /// A plugin or extension the agent's settings list as enabled: Claude Code `enabledPlugins`,
    /// Codex `config.toml` or Gemini CLI `extension-enablement.json`.
    case enabled
    /// A plugin, extension or single skill the agent's settings turn off.
    case disabled
    /// A plugin cache entry. It may be an older or inactive version. The version Codex loads is
    /// `enabled` or `disabled` instead when its config settles it.
    case cached
    /// Atlas found the copy but can't tell whether the agent uses it.
    case unknown
}

public struct SkillLocation: Identifiable, Equatable, Sendable {
    public var id: String { file.path }
    public var canRemove: Bool { removalKind != nil }
    public var removalKind: SkillRemovalKind? { removal?.kind }
    public let file: URL
    public let folder: URL
    /// The folder after following links, so a link and its target compare equal.
    public let resolvedFolder: URL
    public let scope: SkillScope
    public internal(set) var agents: [Agent]
    public let manifest: SkillManifest
    public let origin: String?
    /// Normalised source, such as `github.com/owner/repo` or `plugin:name@market`, when known.
    public let provenance: String?
    /// Plugin or account namespace an agent uses to invoke this copy, such as `anthropic-skills`.
    public let namespace: String?
    public var directorySkill: DirectorySkill? {
        origin.flatMap { URL(string: $0) }.flatMap(DirectorySkill.init(page:))
    }
    public var activityName: String? {
        guard agents.contains(.claude) else { return nil }
        return namespace.map { "\($0):\(folder.lastPathComponent)" } ?? folder.lastPathComponent
    }
    public let linked: Bool
    public let firstSeen: Date
    public let installedAt: Date?
    public let folderCreatedAt: Date?
    public let modifiedAt: Date?
    public let isICloudManaged: Bool
    public let isICloudCopy: Bool

    /// Syncs through iCloud from this Mac. Its files may change in place, since sync uploads the
    /// change, but the folder has to stay put: moving it, trashing it as a spare or turning it into
    /// a link would stop it syncing.
    public var keepsFolderForICloud: Bool { isICloudCopy }
    /// Who else loses this copy if it's removed for `agent`: everyone who reads a shared `.agents/skills`
    /// or `~/.config/agents/skills` folder, and for an agent's own folder only the agents on this Mac. `installed` is empty until
    /// the agents have been looked for, and then everyone counts.
    public func otherReaders(than agent: Agent, installed: Set<Agent>) -> [Agent] {
        let others = agents.filter { $0 != agent }
        if installed.isEmpty || ["/.agents/skills/", "/agents/skills/"].contains(where: folder.path.contains) { return others }
        return others.filter(installed.contains)
    }

    /// Digest of every file in the package, or nil when the package is too large or unreadable.
    public let fingerprint: String?
    /// Git metadata, links or special files make matching package fingerprints insufficient for cleanup.
    public let hasUncomparedContents: Bool
    /// The fingerprint Atlas recorded when it installed this copy.
    public let installedFingerprint: String?
    public let availability: SkillAvailability
    let removal: SkillRemoval?
    /// The saved project this copy belongs to, set by `scan(projects:)`. Nil for personal copies
    /// and for single-project scans.
    public internal(set) var projectID: UUID? = nil
    /// How this copy got here, from install records and managed folders, set by a scan. Nil when
    /// nothing records it.
    public internal(set) var attribution: SkillInstallAttribution? = nil

    /// True when Atlas installed this copy and its files have changed since.
    public var hasLocalModifications: Bool {
        guard let installedFingerprint, let fingerprint else { return false }
        return installedFingerprint != fingerprint
    }
}

struct SkillRemoval: Equatable, Sendable {
    let kind: SkillRemovalKind
    let identity: FileIdentity
}

public struct FileIdentity: Codable, Equatable, Sendable {
    let volume: UInt64
    let inode: UInt64
    let created: Date?

    /// Reads the item itself, not what a link points to. One `lstat`: `attributesOfItem` also reads
    /// extended attributes, which made it the slowest step of a scan. The creation date is built the
    /// way Foundation builds it (from the reference date), so saved history still compares equal.
    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        volume = UInt64(info.st_dev)
        inode = UInt64(info.st_ino)
        let birth = info.st_birthtimespec
        created = Date(timeIntervalSinceReferenceDate:
            TimeInterval(birth.tv_sec - 978_307_200) + TimeInterval(birth.tv_nsec) / 1_000_000_000)
    }
}

public struct Skill: Identifiable, Equatable, Sendable {
    public let id: String
    public let locations: [SkillLocation]
    /// Set when another skill shares this name, such as `github.com/owner/repo`.
    public let qualifier: String?

    init(id: String, locations: [SkillLocation], qualifier: String? = nil) {
        self.id = id
        self.locations = locations
        self.qualifier = qualifier
    }

    public var manifest: SkillManifest { locations[0].manifest }
    public var agents: [Agent] { Set(locations.flatMap(\.agents)).sorted() }
    public var firstSeen: Date? { locations.map(\.firstSeen).min() }
    public var latestInstall: Date? { locations.compactMap(\.installedAt).max() }
    public var lastModified: Date? { locations.compactMap(\.modifiedAt).max() }

    /// Plugin-cache copies may be stale or inactive, so comparisons use active copies and only fall
    /// back to the cache when the skill exists nowhere else.
    public var activeLocations: [SkillLocation] {
        let active = locations.filter { $0.scope != .cache }
        return active.isEmpty ? locations : active
    }

    /// The copies a person can compare and choose between. Built-in and account-synced copies belong
    /// to their agent: nobody can edit or remove them, and an agent invokes them separately, so a
    /// same-named copy elsewhere isn't a conflict. They count only when nothing else is installed.
    var comparableLocations: [SkillLocation] {
        let own = activeLocations.filter { $0.scope != .builtIn && $0.scope != .account }
        return own.isEmpty ? Array(activeLocations.prefix(1)) : own
    }

    public var hasDifferentInstructions: Bool {
        Set(comparableLocations.map(\.manifest.digest)).count > 1
    }

    /// True when active copies differ anywhere in the package, including supporting files.
    public var hasDifferentPackages: Bool { packageComparison.differs }

    public var packageComparison: PackageComparisonSummary {
        PackageComparisonSummary(comparableLocations.lazy.map(\.fingerprint))
    }

    /// Keep a manual choice available when equality could not be established.
    public var needsCopyReview: Bool {
        let comparison = packageComparison
        return comparison.differs || (comparison.isIncomplete && comparableLocations.count > 1)
    }

    /// Number of distinct package versions among comparable copies.
    public var versionCount: Int { packageComparison.fingerprints.count }

    public var hasLocalModifications: Bool { locations.contains(where: \.hasLocalModifications) }

    /// One copy per distinct SKILL.md that differs from `location`, in library order.
    public func otherVersions(than location: SkillLocation) -> [SkillLocation] {
        var seen: Set<SHA256Digest> = [location.manifest.digest]
        return locations.filter { seen.insert($0.manifest.digest).inserted }
    }

    public var isCacheOnly: Bool { locations.allSatisfy { $0.scope == .cache } }

    /// Name plus qualifier, for places that must tell same-named skills apart.
    public var displayName: String {
        qualifier.map { "\(manifest.name) · \($0)" } ?? manifest.name
    }
}

/// A problem Atlas found while scanning, with enough context to act on it.
public struct ScanIssue: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case unreadableFolder, brokenLink, invalidManifest, oversizedPackage, history
        /// A skills folder holds more folders than Atlas walks, usually through a link to a large tree.
        case tooManyFolders
    }

    public var id: String { "\(kind.rawValue):\(path ?? ""):\(message)" }
    public let kind: Kind
    public let path: String?
    public let message: String

    init(_ kind: Kind, path: String? = nil, _ message: String) {
        self.kind = kind
        self.path = path
        self.message = message
    }

    public var title: String {
        switch kind {
        case .unreadableFolder: "Folder can’t be read"
        case .brokenLink: "Broken link"
        case .invalidManifest: "SKILL.md can’t be read"
        case .oversizedPackage: "Package too large to fingerprint"
        case .history: "Atlas history"
        case .tooManyFolders: "Too many folders to search"
        }
    }
}

public struct AtlasError: LocalizedError {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// How far below a root one agent looks for skills.
struct AgentReach: Hashable {
    var depth: Int
    var readsRootManifest: Bool
}

struct SkillRoot {
    let url: URL
    let agents: [Agent]
    /// Per-agent depth rules. Roots without entries attribute every folder to `agents`.
    var reach: [Agent: AgentReach] = [:]
    let scope: SkillScope
    var depth = 1
    var origin: String?
    var claudeNamespace: String?
    var excludedFolders: Set<String> = []
    var availability: SkillAvailability?
    /// Per-skill settings applied on top of `availability`.
    var skillSwitches: SkillSwitches?
}

public func isInstallableSkillName(_ name: String) -> Bool {
    name.count <= ManifestValidator.maxNameLength && name.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil
}

/// Claude Code keeps account-synced skills under these names, so a copy can't use them.
func checkNameNotReserved(_ name: String, for agent: Agent) throws {
    if agent == .claude && ["synced", "anthropic-skills"].contains(name) {
        throw AtlasError("Claude Code reserves the name “\(name)”.")
    }
}

extension Date {
    /// Archives and package caches often zero file timestamps. Treat anything before 1980 as unknown.
    var plausibleFileDate: Date? { timeIntervalSince1970 > 315_532_800 ? self : nil }
}

extension Collection where Element == SkillLocation {
    /// Preserve the user's agent order and exclude compatibility-only agents and cached packages.
    public func readers(among candidates: [Agent]) -> [Agent] {
        let available = Set(lazy.filter { $0.scope != .cache }.flatMap(\.agents))
        return candidates.filter(available.contains)
    }
}
