import Foundation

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
            if let data = readSmallFile(url.appending(path: "SKILL.md"), limit: PackageFileReader.manifestLimit),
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
