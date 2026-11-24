import Foundation

/// skills.sh search and download, through the existing `SkillsDirectory` client.
///
/// Uses the endpoints the `skills` CLI calls (`/api/search`, `/api/download/...`). They are
/// unauthenticated but undocumented, so they may change without notice. skills.sh is the only
/// source that reports popularity (install counts).
public struct SkillsShSource: SkillSource {
    public let query: String

    public init(query: String) { self.query = query }

    public var displayName: String { "Skills.sh" }

    public func list() async throws -> RemoteListing {
        let results = try await SkillsDirectory.search(query)
        return RemoteListing(skills: results.map(Self.remoteSkill), warnings: [], revision: nil)
    }

    static func remoteSkill(_ skill: DirectorySkill) -> RemoteSkill {
        let parts = skill.source.split(separator: "/")
        let repository = parts.count == 2 ? "https://github.com/\(skill.source)" : nil
        return RemoteSkill(
            id: "skills.sh/" + skill.id, name: skill.name, author: parts.count == 2 ? String(parts[0]) : skill.source,
            repository: repository, installs: skill.installs, origin: .skillsSh(skill),
            provenance: ProvenanceRecord(kind: .skillsSh, repository: repository)
        )
    }

    public func stage(_ skill: RemoteSkill) async throws -> StagedPackage {
        guard case .skillsSh(let entry) = skill.origin else { throw AtlasError("This skill doesn’t come from Skills.sh.") }
        return try await Self.stage(SkillsDirectory.download(entry), remote: skill)
    }

    /// Stages an already downloaded package so it reviews and installs like any other source.
    public static func stage(_ package: DirectoryPackage, remote: RemoteSkill? = nil) async throws -> StagedPackage {
        let repository = DirectorySkill(page: package.page).flatMap { entry in
            entry.source.split(separator: "/").count == 2 ? "https://github.com/\(entry.source)" : nil
        }
        let provenance = ProvenanceRecord(kind: .skillsSh, repository: repository, contentHash: package.hash)
        return try await StagedPackage.make(provenance: provenance, origin: package.page.absoluteString, remote: remote) {
            try package.write(to: $0)
        }
    }
}

/// A folder on this Mac, or a folder of skill folders.
public struct LocalFolderSource: SkillSource {
    public let folder: URL

    public init(folder: URL) { self.folder = folder.standardizedFileURL }

    public var displayName: String { folder.lastPathComponent }

    public func list() async throws -> RemoteListing {
        let manager = FileManager.default
        var folders: [URL] = []
        if manager.fileExists(atPath: folder.appending(path: "SKILL.md").path) {
            folders = [folder]
        } else {
            for child in children(folder) where manager.fileExists(atPath: child.appending(path: "SKILL.md").path) {
                folders.append(child)
            }
        }
        let skills = folders.map { url -> RemoteSkill in
            var skill = RemoteSkill(id: url.path, name: url.lastPathComponent, origin: .local(url),
                                    provenance: ProvenanceRecord(kind: .local, repository: url.path))
            if let data = readSmallFile(url.appending(path: "SKILL.md"), limit: 2_000_000),
               let manifest = try? SkillManifest.read(data, fallback: skill.name) {
                skill.apply(manifest)
            }
            skill.lastUpdated = try? url.appending(path: "SKILL.md").resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return skill
        }
        return RemoteListing(skills: skills, warnings: [], revision: nil)
    }

    public func stage(_ skill: RemoteSkill) async throws -> StagedPackage {
        guard case .local(let url) = skill.origin else { throw AtlasError("This skill isn’t a local folder.") }
        return try await Self.stage(url, remote: skill)
    }

    public static func stage(_ url: URL, remote: RemoteSkill? = nil) async throws -> StagedPackage {
        let source = url.resolvingSymlinksInPath().standardizedFileURL
        return try await StagedPackage.make(
            provenance: ProvenanceRecord(kind: .local, repository: url.path), origin: url.path, remote: remote
        ) { staging in
            // copyItem copies links as links; staging then refuses them.
            try FileManager.default.copyItem(at: source, to: staging)
        }
    }
}
