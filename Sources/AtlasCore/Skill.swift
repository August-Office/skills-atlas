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
        let data = try Data(contentsOf: url)
        let document = try ManifestDocument(data)
        let parsed = (try? Yams.load(yaml: String(document.frontmatter))) as? [String: Any]
        let name = (parsed?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = (parsed?["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var metadata: [String: String] = [:]
        for (key, value) in parsed?["metadata"] as? [String: Any] ?? [:] {
            if let value = scalar(value) { metadata[key] = value }
        }
        for key in ["author", "version", "license", "compatibility", "allowed-tools", "model", "source"] {
            if let value = scalar(parsed?[key]) { metadata[key] = value }
        }
        return Self(
            name: name.flatMap { $0.isEmpty ? nil : $0 } ?? fallback,
            description: description ?? "",
            metadata: metadata,
            digest: SHA256.hash(data: data),
            warning: name?.isEmpty != false || description?.isEmpty != false
                ? "The manifest is missing a valid name or description." : nil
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
            throw AtlasError("SKILL.md could not be read as UTF-8.")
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

public struct SkillLocation: Identifiable, Sendable {
    public var id: String { file.path }
    public let file: URL
    public let folder: URL
    public let scope: SkillScope
    public let agents: [Agent]
    public let manifest: SkillManifest
    public let origin: String?
    public let activityName: String?
    public let linked: Bool
    public let firstSeen: Date
    public let installedAt: Date?
    public let folderCreatedAt: Date?
    public let modifiedAt: Date?
    public let canRemove: Bool
}

public struct Skill: Identifiable, Sendable {
    public let id: String
    public let locations: [SkillLocation]

    public var manifest: SkillManifest { locations[0].manifest }
    public var agents: [Agent] { Agent.allCases.filter(Set(locations.flatMap(\.agents)).contains) }
    public var firstSeen: Date? { locations.map(\.firstSeen).min() }
    public var latestInstall: Date? { locations.compactMap(\.installedAt).max() }
    public var hasDifferentInstructions: Bool { Set(locations.map(\.manifest.digest)).count > 1 }
    public var isCacheOnly: Bool { locations.allSatisfy { $0.scope == .cache } }
}

public struct SkillFile: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let url: URL
    public let isLink: Bool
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
}
