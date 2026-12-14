import Foundation

/// `manifest.json` inside a `Skills Atlas Backup <date>.zip`. Lists every Atlas-installed copy that
/// was backed up, where it belongs, and the fingerprint of the bundled package.
public struct LibraryBackupManifest: Codable, Sendable {
    public static let format = "skills-atlas.backup"

    public struct Entry: Codable, Sendable {
        public let name: String
        public let originalPath: String
        /// The agent whose install folder holds the copy, when Atlas can tell.
        public let agent: String?
        /// The project folder for project copies; nil for personal copies.
        public let projectPath: String?
        /// The install receipt's source.
        public let source: String
        public let installedAt: Date
        public let installedFingerprint: String?
        public let fingerprint: String
        public let locallyModified: Bool
        /// Relative to the backup folder, such as `packages/001-review`.
        public let package: String
    }

    public struct Skipped: Codable, Sendable {
        public let path: String
        public let reason: String
    }

    public let format: String
    public let version: Int
    public let createdAt: Date
    public let entries: [Entry]
    public let skipped: [Skipped]
}

/// A validated backup, staged and planned. Run `plan` with `execute(_:replacing:)`, then call
/// `discardRestore` to delete the staged files.
public struct RestorePreparation: Identifiable, Sendable {
    public let id: UUID
    public let manifest: LibraryBackupManifest
    public let plan: InstallPlan
    let staging: URL
}

extension Library {
    /// The agent and project whose install folder `folder` is, so a restore can go back through the
    /// install pipeline to the same place.
    func installSlot(for folder: URL, name: String) -> (agent: Agent, project: URL?)? {
        let path = folder.standardizedFileURL.path
        guard folder.lastPathComponent == name else { return nil }
        for definition in discovery.registry.all {
            if destination(for: name, agent: definition.agent, project: nil).standardizedFileURL.path == path {
                return (definition.agent, nil)
            }
        }
        for definition in discovery.registry.all {
            let suffix = "/" + definition.projectInstall + "/" + name
            if path.hasSuffix(suffix) {
                let project = URL(fileURLWithPath: String(path.dropLast(suffix.count)), isDirectory: true)
                if destination(for: name, agent: definition.agent, project: project).standardizedFileURL.path == path {
                    return (definition.agent, project)
                }
            }
        }
        return nil
    }

    /// Backs up every copy Atlas installed (from its receipts) that is still in place into a dated
    /// zip in `directory`, with a manifest. Copies Atlas didn't install aren't included. Returns the
    /// archive.
    public func backupManagedSkills(to directory: URL) throws -> URL {
        let manager = FileManager.default
        let history = try loadHistory()
        let title = "Skills Atlas Backup \(timestampForFileName())"
        let staging = directory.appending(path: ".atlas-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        let folder = staging.appending(path: title, directoryHint: .isDirectory)
        try manager.createDirectory(at: folder.appending(path: "packages"), withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }

        var entries: [LibraryBackupManifest.Entry] = []
        var skipped: [LibraryBackupManifest.Skipped] = []
        for (key, seen) in history.locations.sorted(by: { $0.key < $1.key }) {
            guard let installation = seen.installation else { continue }
            let skill = URL(fileURLWithPath: key).deletingLastPathComponent()
            guard exists(skill) else { continue }
            guard !isSymbolicLink(skill), let identity = FileIdentity(skill), identity == seen.identity else {
                skipped.append(.init(path: skill.path, reason: "The folder was replaced after Atlas installed it."))
                continue
            }
            do {
                let manifest = try inspect(folder: skill)
                let relative = String(format: "packages/%03d-%@", entries.count + 1, safeFileName(manifest.name))
                let inventory = try stagePackage(from: skill, to: folder.appending(path: relative, directoryHint: .isDirectory),
                                                 expectedFingerprint: nil)
                guard let fingerprint = inventory.fingerprint else { throw AtlasError("Atlas couldn’t calculate a fingerprint for this skill’s files.") }
                let slot = installSlot(for: skill, name: manifest.name)
                entries.append(.init(
                    name: manifest.name, originalPath: skill.path, agent: slot?.agent.rawValue, projectPath: slot?.project?.path,
                    source: installation.source, installedAt: installation.date, installedFingerprint: installation.fingerprint,
                    fingerprint: fingerprint, locallyModified: installation.fingerprint.map { $0 != fingerprint } ?? false,
                    package: relative
                ))
            } catch {
                skipped.append(.init(path: skill.path, reason: error.localizedDescription))
            }
        }
        guard !entries.isEmpty else { throw AtlasError("There are no Atlas-installed skills to back up yet.") }
        let manifest = LibraryBackupManifest(format: LibraryBackupManifest.format, version: 1, createdAt: Date(),
                                             entries: entries, skipped: skipped)
        try PortableJSON.write(manifest, to: folder.appending(path: "manifest.json"))
        let archive = staging.appending(path: "archive.zip")
        try DittoArchive.create(from: folder, at: archive)
        let target = directory.appending(path: title + ".zip")
        try publishExclusively(archive, to: target)
        return target
    }

    /// Opens a backup, checks every package against the manifest, and plans putting each copy back.
    /// Missing copies are installed; identical ones are skipped; copies that differ (including local
    /// edits) are conflicts and are replaced only if the person picks them.
    public func prepareRestore(from archive: URL) throws -> RestorePreparation {
        let id = UUID()
        let staging = stateDirectory.appending(path: "imports/\(id.uuidString)", directoryHint: .isDirectory)
        do {
            guard try Self.isZip(archive) else { throw AtlasError("Choose a Skills Atlas backup (.zip).") }
            try DittoArchive.extract(archive, into: staging)
            try validatePackage(staging)
            let root = try Self.singleFolder(in: staging)
            guard let manifest = try PortableJSON.read(LibraryBackupManifest.self, from: root.appending(path: "manifest.json"),
                                                       limit: 8 * 1024 * 1024)
            else { throw AtlasError("This archive has no backup manifest.") }
            guard manifest.format == LibraryBackupManifest.format else { throw AtlasError("This isn’t a Skills Atlas backup.") }
            guard manifest.version == 1 else { throw AtlasError("This backup was made by a newer version of Atlas.") }
            var items: [InstallPlan.Item] = []
            var packages = Set<String>()
            for entry in manifest.entries {
                guard isInstallableSkillName(entry.name) else { throw AtlasError("The backup lists an invalid skill name.") }
                let parts = entry.package.split(separator: "/", omittingEmptySubsequences: false)
                guard parts.count == 2, parts[0] == "packages", !parts[1].isEmpty, !parts[1].hasPrefix("."),
                      packages.insert(entry.package).inserted
                else { throw AtlasError("The backup’s package path for “\(entry.name)” is invalid.") }
                let package = root.appending(path: entry.package, directoryHint: .isDirectory)
                let inventory = try PackageScanner.inventory(of: package)
                guard inventory.blockingEntries.isEmpty, inventory.fingerprint == entry.fingerprint else {
                    throw AtlasError("The backup of “\(entry.name)” doesn’t match its manifest. The archive may have been altered.")
                }
                guard let agentID = entry.agent, let agent = discovery.registry.definition(agentID)?.agent else {
                    items.append(InstallPlan.Item(
                        name: entry.name, agent: nil, project: nil, destination: URL(fileURLWithPath: entry.originalPath),
                        source: package, sourceFingerprint: entry.fingerprint, origin: entry.source,
                        action: .unavailable("Atlas can’t tell which agent folder this copy belongs to. Export it from the backup by hand."),
                        existingIdentity: nil, notes: []))
                    continue
                }
                let project = entry.projectPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                var notes: [String] = []
                if entry.locallyModified { notes.append("This backup includes edits made after Atlas installed it.") }
                let item = planItem(name: entry.name, source: package, fingerprint: entry.fingerprint, agent: agent,
                                    project: project, origin: entry.source, notes: notes)
                if item.destination?.path != URL(fileURLWithPath: entry.originalPath).standardizedFileURL.path {
                    items.append(InstallPlan.Item(
                        name: item.name, agent: item.agent, project: item.project, destination: item.destination, source: item.source,
                        sourceFingerprint: item.sourceFingerprint, origin: item.origin, action: item.action,
                        existingIdentity: item.existingIdentity, notes: item.notes + ["\(agent.name)’s install folder changed since the backup. Atlas will restore to the current one."]))
                } else {
                    items.append(item)
                }
            }
            let plan = InstallPlan(title: "the backup from \(manifest.createdAt.formatted(date: .abbreviated, time: .shortened))", items: items)
            return RestorePreparation(id: id, manifest: manifest, plan: plan, staging: staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    public func discardRestore(_ restore: RestorePreparation) {
        try? FileManager.default.removeItem(at: restore.staging)
    }
}
