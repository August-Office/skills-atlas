import Foundation

/// A description of the library for people and other tools: skills, copies, agents, scopes,
/// sources, fingerprints and versions. It never contains file contents.
public struct LibraryInventory: Codable, Sendable {
    public static let format = "skills-atlas.inventory"

    public struct AgentEntry: Codable, Sendable {
        public let id: String
        public let name: String
    }

    public struct ProjectEntry: Codable, Sendable {
        public let id: UUID
        public let name: String
        public let path: String
        public let available: Bool
        /// Nested scopes, relative to the project folder. Empty string is the root.
        public let scopes: [String]
    }

    public struct CopyEntry: Codable, Sendable {
        public let path: String
        /// `personal`, `project`, `plugin`, `cache`, `account` or `builtIn`.
        public let scope: String
        public let projectID: UUID?
        /// Relative to the project folder, for copies in nested scopes.
        public let projectScope: String?
        public let agents: [String]
        public let version: String?
        public let fingerprint: String?
        public let installedFingerprint: String?
        public let locallyModified: Bool
        public let linked: Bool
        public let source: String?
        /// Display name of who installed this copy, when an install record or managed folder says.
        public let installedBy: String?
    }

    public struct SkillEntry: Codable, Sendable {
        public let id: String
        public let name: String
        public let description: String
        public let sources: [String]
        public let versions: [String]
        public let copiesDiffer: Bool
        public let uncheckedCopies: Int?
        /// Display names of who installed the skill's active copies, agents first. Empty when unrecorded.
        public let installedBy: [String]
        public let copies: [CopyEntry]
    }

    public let format: String
    public let version: Int
    public let generatedAt: Date
    public let agents: [AgentEntry]
    public let projects: [ProjectEntry]
    public let skills: [SkillEntry]
    /// Missing in older exports and when every requested scope was scanned.
    public let scanWarnings: [String]?

    public init(_ catalog: ProjectCatalog, generatedAt: Date = Date(), registry: AgentRegistry = .shared) {
        let warnings = catalog.issues.map { issue in
            [issue.title, issue.path.map(abbreviate)].compactMap { $0 }.joined(separator: " · ")
        } + catalog.unavailable.map { "Project unavailable · " + abbreviate($0.project.path) }
        scanWarnings = warnings.isEmpty ? nil : warnings
        format = Self.format
        version = 1
        self.generatedAt = generatedAt
        var agentIDs = Set<Agent>()
        skills = catalog.skills.map { skill in
            let copies = skill.locations.map { location -> CopyEntry in
                agentIDs.formUnion(location.agents)
                var projectScope: String?
                if case .project(_, let subpath)? = catalog.scope(of: location) { projectScope = subpath }
                return CopyEntry(
                    path: abbreviate(location.folder.path), scope: Self.scopeName(location.scope),
                    projectID: location.projectID, projectScope: projectScope,
                    agents: location.agents.map(\.rawValue), version: location.manifest.version,
                    fingerprint: location.fingerprint, installedFingerprint: location.installedFingerprint,
                    locallyModified: location.hasLocalModifications, linked: location.linked, source: location.provenance,
                    installedBy: location.installer?.name
                )
            }
            return SkillEntry(
                id: skill.id, name: skill.manifest.name, description: skill.manifest.description,
                sources: Array(Set(skill.locations.compactMap(\.provenance))).sorted(),
                versions: Array(Set(skill.locations.compactMap(\.manifest.version))).sorted(),
                copiesDiffer: skill.hasDifferentPackages, uncheckedCopies: skill.packageComparison.uncheckedCopies,
                installedBy: skill.installers.map(\.name), copies: copies
            )
        }
        agents = agentIDs.sorted().map {
            AgentEntry(id: $0.rawValue, name: registry.definition($0.rawValue)?.name ?? $0.rawValue)
        }
        projects = catalog.projects.map { project in
            ProjectEntry(id: project.id, name: project.name, path: abbreviate(project.path), available: true,
                         scopes: catalog.scopes.filter { $0.projectID == project.id }.map(\.relativePath))
        } + catalog.unavailable.map {
            ProjectEntry(id: $0.project.id, name: $0.project.name, path: abbreviate($0.project.path), available: false, scopes: [])
        }
    }

    static func scopeName(_ scope: SkillScope) -> String {
        switch scope {
        case .personal: "personal"
        case .project: "project"
        case .account: "account"
        case .builtIn: "builtIn"
        case .plugin: "plugin"
        case .cache: "cache"
        }
    }

    public func json() throws -> Data { try PortableJSON.encoder().encode(self) }

    public func markdown() -> String {
        var lines = ["# Skills Atlas inventory", ""]
        lines.append("Generated \(generatedAt.formatted(.iso8601)). \(skills.count) skills, \(skills.reduce(0) { $0 + $1.copies.count }) copies.")
        lines.append("")
        if let scanWarnings {
            lines += ["## Partial inventory", ""]
            lines += scanWarnings.map { "- " + Self.escape($0) }
            lines.append("")
        }
        if !agents.isEmpty {
            lines.append("**Agents:** " + agents.map(\.name).joined(separator: ", "))
            lines.append("")
        }
        if !projects.isEmpty {
            lines += ["## Projects", ""]
            for project in projects {
                let nested = project.scopes.filter { !$0.isEmpty }
                lines.append("- **\(Self.escape(project.name))**: `\(project.path)`\(project.available ? "" : " (unavailable)")"
                             + (nested.isEmpty ? "" : " · nested: " + nested.map { "`\($0)`" }.joined(separator: ", ")))
            }
            lines.append("")
        }
        lines += ["## Skills", ""]
        for skill in skills {
            lines.append("### \(Self.escape(skill.name))")
            lines.append("")
            if !skill.description.isEmpty { lines += [Self.escape(skill.description), ""] }
            var facts: [String] = []
            if !skill.sources.isEmpty { facts.append("Source: " + skill.sources.joined(separator: ", ")) }
            if !skill.versions.isEmpty { facts.append("Version: " + skill.versions.joined(separator: ", ")) }
            if !skill.installedBy.isEmpty { facts.append("Installed by: " + skill.installedBy.joined(separator: ", ")) }
            if skill.copiesDiffer { facts.append("Copies differ") }
            if let count = skill.uncheckedCopies { facts.append("Unchecked copies: \(count)") }
            if !facts.isEmpty { lines += [facts.joined(separator: " · "), ""] }
            lines.append("| Location | Scope | Agents | Fingerprint | Notes |")
            lines.append("|---|---|---|---|---|")
            for copy in skill.copies {
                let names = copy.agents.map { Agent(rawValue: $0)?.name ?? $0 }.joined(separator: ", ")
                let print = copy.fingerprint.map { "`" + $0.dropFirst("sha256:".count).prefix(12) + "`" } ?? "—"
                var notes: [String] = []
                if copy.locallyModified { notes.append("modified since install") }
                if copy.linked { notes.append("link") }
                if let scope = copy.projectScope, !scope.isEmpty { notes.append("in `\(scope)`") }
                lines.append("| `\(copy.path)` | \(copy.scope) | \(names) | \(print) | \(notes.joined(separator: ", ")) |")
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }
}

public enum SkillExportFormat: Sendable {
    case folder, zip
}

extension Library {
    /// Writes `<base>.json` and `<base>.md` describing the library into `directory`. Never replaces
    /// existing files. Returns both URLs.
    public func exportInventory(_ catalog: ProjectCatalog, to directory: URL, baseName: String? = nil) throws -> [URL] {
        let inventory = LibraryInventory(catalog)
        let base = safeFileName(baseName ?? "Skills Atlas Inventory \(timestampForFileName())")
        let staging = directory.appending(path: ".atlas-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        try inventory.json().write(to: staging.appending(path: "inventory.json"))
        try Data(inventory.markdown().utf8).write(to: staging.appending(path: "inventory.md"))
        let json = directory.appending(path: base + ".json")
        let markdown = directory.appending(path: base + ".md")
        guard !exists(json), !exists(markdown) else { throw AtlasError("An inventory named “\(base)” already exists in this folder.") }
        try publishExclusively(staging.appending(path: "inventory.json"), to: json)
        try publishExclusively(staging.appending(path: "inventory.md"), to: markdown)
        return [json, markdown]
    }

    /// Exports one skill package as a folder or a zip, without `.git`, `.DS_Store` or `__MACOSX`.
    /// Pass the fingerprint the person reviewed; Atlas refuses if the package changed since.
    public func exportSkill(folder: URL, to directory: URL, format: SkillExportFormat,
                            reviewedFingerprint: String? = nil) throws -> URL {
        let manager = FileManager.default
        let manifest = try inspect(folder: folder.resolvingSymlinksInPath())
        let name = safeFileName(manifest.name, fallback: folder.lastPathComponent)
        let staging = directory.appending(path: ".atlas-export-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let copy = staging.appending(path: name, directoryHint: .isDirectory)
        try stagePackage(from: folder, to: copy, expectedFingerprint: reviewedFingerprint)
        switch format {
        case .folder:
            let target = directory.appending(path: name, directoryHint: .isDirectory)
            try publishExclusively(copy, to: target)
            return target
        case .zip:
            let archive = staging.appending(path: "archive.zip")
            try DittoArchive.create(from: copy, at: archive)
            let target = directory.appending(path: name + ".zip")
            try publishExclusively(archive, to: target)
            return target
        }
    }
}
