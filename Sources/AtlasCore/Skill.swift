import CryptoKit
import Foundation
import Yams

public enum Agent: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex, claude, cursor, gemini, openCode

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .cursor: "Cursor"
        case .gemini: "Gemini CLI"
        case .openCode: "OpenCode"
        }
    }

    public var icon: String {
        switch self {
        case .codex: "terminal"
        case .claude: "asterisk"
        case .cursor: "cursorarrow"
        case .gemini: "sparkle"
        case .openCode: "chevron.left.forwardslash.chevron.right"
        }
    }
}

public struct SkillManifest: Sendable {
    public let name: String
    public let description: String
    public let metadata: [String: String]
    let digest: SHA256Digest
    public let warning: String?

    public var version: String? { metadata["version"] }

    static func read(_ url: URL, fallback: String) throws -> Self {
        try read(Data(contentsOf: url), fallback: fallback)
    }

    static func read(_ data: Data, fallback: String) throws -> Self {
        let document = try ManifestDocument(data)
        let frontmatter = String(document.frontmatter)
        let parsed = (try? Yams.load(yaml: frontmatter)) as? [String: Any]
        // Keep scalars as written: `version: 1.10` must not become "1.1".
        let raw = (try? Yams.compose(yaml: frontmatter))?.mapping
        let name = (parsed?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = (parsed?["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var metadata: [String: String] = [:]
        let rawMetadata = raw?["metadata"]?.mapping
        for (key, value) in parsed?["metadata"] as? [String: Any] ?? [:] {
            if let value = rawMetadata?[key]?.scalar?.string ?? scalar(value) { metadata[key] = value }
        }
        for key in ["author", "version", "license", "compatibility", "allowed-tools", "model", "source"] {
            if let value = raw?[key]?.scalar?.string ?? scalar(parsed?[key]) { metadata[key] = value }
            else if let list = raw?[key]?.sequence?.compactMap(\.scalar?.string), !list.isEmpty {
                metadata[key] = list.joined(separator: ", ")
            }
        }
        return Self(
            name: name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback,
            description: description ?? "",
            metadata: metadata,
            digest: SHA256.hash(data: data),
            warning: name?.isEmpty != false || description?.isEmpty != false
                ? "Add a name and description to SKILL.md." : nil
        )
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

    static func read(_ data: Data) throws -> Self {
        let document = try ManifestDocument(data)
        return Self(
            frontmatter: document.frontmatter.trimmingCharacters(in: .newlines),
            body: document.body.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}

private struct ManifestDocument {
    let frontmatter: Substring
    let body: Substring

    init(_ data: Data) throws {
        guard let source = String(data: data, encoding: .utf8) else {
            throw AtlasError("Save SKILL.md as UTF-8 text and try again.")
        }
        if let opening = source.firstIndex(where: \.isNewline), source[..<opening] == "---" {
            let start = source.index(after: opening)
            var line = start
            while let newline = source[line...].firstIndex(where: \.isNewline) {
                if source[line..<newline] == "---" {
                    frontmatter = source[start..<line]
                    body = source[source.index(after: newline)...]
                    return
                }
                line = source.index(after: newline)
            }
            if source[line...] == "---" {
                frontmatter = source[start..<line]
                body = ""
                return
            }
        }
        frontmatter = ""
        body = source[...]
    }
}

public enum SkillScope: String, Sendable {
    case personal = "Personal"
    case project = "Project"
    case account = "Account-synced"
    case builtIn = "Built-in"
    case plugin = "Plugin"
    case cache = "Plugin cache"
}

public enum SkillRemovalKind: Equatable, Sendable {
    case folder, link
}

/// What Atlas can say about whether an agent will load a copy. Atlas only claims what it can check:
/// a folder an agent scans is `available`, never "loaded".
public enum SkillAvailability: String, Sendable {
    /// In a folder the agent scans. Agent settings or project trust may still hide it.
    case available
    /// A plugin the agent's settings list as enabled.
    case enabled
    /// A plugin the agent's settings list as disabled.
    case disabled
    /// A plugin cache entry. It may be an older or inactive version.
    case cached
    /// Atlas found the copy but can't tell whether the agent uses it.
    case unknown
}

public struct SkillLocation: Identifiable, Sendable {
    public var id: String { file.path }
    public var canRemove: Bool { removalKind != nil }
    public var removalKind: SkillRemovalKind? { removal?.kind }
    public let file: URL
    public let folder: URL
    /// The folder after following links, so a link and its target compare equal.
    public let resolvedFolder: URL
    public let scope: SkillScope
    public let agents: [Agent]
    public let manifest: SkillManifest
    public let origin: String?
    /// Normalised source, such as `github.com/owner/repo` or `plugin:name@market`, when known.
    public let provenance: String?
    /// Plugin or account namespace an agent uses to invoke this copy, such as `anthropic-skills`.
    public let namespace: String?
    public var directorySkill: DirectorySkill? {
        origin.flatMap { URL(string: $0) }.flatMap(DirectorySkill.init(page:))
    }
    public let activityName: String?
    public let linked: Bool
    public let firstSeen: Date
    public let installedAt: Date?
    public let folderCreatedAt: Date?
    public let modifiedAt: Date?
    public let isICloudManaged: Bool
    public let isICloudCopy: Bool
    /// Digest of every file in the package, or nil when the package is too large or unreadable.
    public let fingerprint: String?
    /// The fingerprint Atlas recorded when it installed this copy.
    public let installedFingerprint: String?
    public let availability: SkillAvailability
    let removal: SkillRemoval?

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

struct FileIdentity: Codable, Equatable, Sendable {
    let volume: UInt64
    let inode: UInt64
    let created: Date?

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let volume = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber
        else { return nil }
        self.volume = volume.uint64Value
        self.inode = inode.uint64Value
        created = attributes[.creationDate] as? Date
    }
}

public struct Skill: Identifiable, Sendable {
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
    public var agents: [Agent] { Agent.allCases.filter(Set(locations.flatMap(\.agents)).contains) }
    public var firstSeen: Date? { locations.map(\.firstSeen).min() }
    public var latestInstall: Date? { locations.compactMap(\.installedAt).max() }
    public var lastModified: Date? { locations.compactMap(\.modifiedAt).max() }

    /// Plugin-cache copies may be stale or inactive, so comparisons use active copies and only fall
    /// back to the cache when the skill exists nowhere else.
    public var activeLocations: [SkillLocation] {
        let active = locations.filter { $0.scope != .cache }
        return active.isEmpty ? locations : active
    }

    public var hasDifferentInstructions: Bool {
        Set(activeLocations.map(\.manifest.digest)).count > 1
    }

    /// True when active copies differ anywhere in the package, including supporting files.
    public var hasDifferentPackages: Bool {
        let fingerprints = activeLocations.map { $0.fingerprint ?? "unknown:" + $0.id }
        return Set(fingerprints).count > 1
    }

    /// Number of distinct package versions among active copies.
    public var versionCount: Int {
        Set(activeLocations.map { $0.fingerprint ?? "unknown:" + $0.id }).count
    }

    public var hasLocalModifications: Bool { locations.contains(where: \.hasLocalModifications) }

    /// One copy per distinct SKILL.md that differs from `location`, in library order.
    public func otherVersions(than location: SkillLocation) -> [SkillLocation] {
        var seen: Set<SHA256Digest> = [location.manifest.digest]
        return locations.filter { seen.insert($0.manifest.digest).inserted }
    }

    /// One copy per distinct package that differs from `location`, in library order.
    public func otherPackages(than location: SkillLocation) -> [SkillLocation] {
        var seen: Set<String> = [location.fingerprint ?? location.id]
        return locations.filter { seen.insert($0.fingerprint ?? $0.id).inserted }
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
        }
    }
}

public struct AtlasError: LocalizedError {
    public let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct SkillRoot {
    let url: URL
    let agents: [Agent]
    let scope: SkillScope
    var depth = 1
    var origin: String?
    var claudeNamespace: String?
    var excludedFolders: Set<String> = []
    var availability: SkillAvailability?
}

func isInstallableSkillName(_ name: String) -> Bool {
    name.count <= 64 && name.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil
}

extension Date {
    /// Archives and package caches often zero file timestamps. Treat anything before 1980 as unknown.
    var plausibleFileDate: Date? { timeIntervalSince1970 > 315_532_800 ? self : nil }
}
