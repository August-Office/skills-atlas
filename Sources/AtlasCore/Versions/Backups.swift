import Darwin
import Foundation

extension PackageInventory {
    var hasUnrestorableContents: Bool {
        excluded.contains { $0.name == ".git" } || !blockingEntries.isEmpty
    }

    func validateReplacementTarget() throws {
        if hasUnrestorableContents {
            throw AtlasError("This copy contains Git metadata or files Atlas can’t restore. The folder was left in place.")
        }
    }
}

enum RecordedSkillInstaller: String, Codable, Sendable {
    case atlas, iCloud
}

/// An Atlas install receipt, as recorded in `catalog.json`.
public struct InstallReceipt: Hashable, Sendable, Codable {
    public let installedAt: Date
    /// The origin string: a URL, a git URL, a file path or "iCloud Drive".
    public let source: String
    public let fingerprint: String?
    public let provenance: ProvenanceRecord?
    public let updatedAt: Date?
    /// The backup this package was restored from, after a rollback.
    public let restoredFrom: String?
    let installer: RecordedSkillInstaller?

    var originalInstaller: RecordedSkillInstaller? {
        if let installer { return installer }
        if source == "iCloud Drive" { return .iCloud }
        return updatedAt == nil ? .atlas : nil
    }

    init(_ installation: Library.Installation) {
        installedAt = installation.date
        source = installation.source
        fingerprint = installation.fingerprint
        provenance = installation.provenance
        updatedAt = installation.updated
        restoredFrom = installation.restoredFrom
        installer = installation.installer
    }
}

/// How many backups Atlas keeps.
public struct BackupPolicy: Sendable {
    public var maxVersionsPerSkill: Int
    public var maxTotalBytes: Int64

    public init(maxVersionsPerSkill: Int = 5, maxTotalBytes: Int64 = 200 * 1024 * 1024) {
        self.maxVersionsPerSkill = maxVersionsPerSkill
        self.maxTotalBytes = maxTotalBytes
    }

    public static let standard = BackupPolicy()
}

/// The result of a rollback.
public struct RollbackOutcome: Sendable {
    /// The copy that was replaced, saved first so the rollback can be undone. Nil when the copy
    /// already matched the version.
    public let backup: BackupVersion?
    public let lock: SkillsCLILockSync
}

/// A saved copy of a package, taken before Atlas replaced it.
public struct BackupVersion: Identifiable, Hashable, Sendable, Codable {
    public enum Reason: String, Hashable, Sendable, Codable {
        case update, overwrite, keepBoth, rollback, manual
        /// Saved before a newer copy from iCloud replaced it.
        case iCloud
    }

    /// `<skill>/<timestamp>-<fingerprint prefix>`.
    public let id: String
    public let skillName: String
    /// The folder the package was copied from.
    public let originalPath: String
    public let fingerprint: String
    public let createdAt: Date
    public let reason: Reason
    /// Pinned backups (local edits kept with "keep both") are never pruned automatically.
    public let pinned: Bool
    public let totalBytes: Int64
    /// The receipt of the copy when it was backed up, so a rollback can restore its provenance.
    public let receipt: InstallReceipt?
    public let version: String?
    /// The `skills` CLI lock fields of the copy when it was backed up, so a rollback can restore them.
    public let lock: SkillsCLILockSnapshot?

    /// Set when loaded from disk.
    public internal(set) var folder: URL = URL(fileURLWithPath: "/")
    public var packageFolder: URL { folder.appending(path: "package", directoryHint: .isDirectory) }

    enum CodingKeys: String, CodingKey {
        case id, skillName, originalPath, fingerprint, createdAt, reason, pinned, totalBytes, receipt, version, lock
    }
}

/// `stateDirectory/backups/<skill>/<timestamp>-<fingerprint prefix>/{package/, manifest.json}`.
struct BackupStore {
    let root: URL

    static func key(for name: String) -> String {
        isInstallableSkillName(name) ? name : "skill-" + String(name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .prefix(40).map(Character.init)).lowercased()
    }

    func versions(for name: String) -> [BackupVersion] {
        versions(in: root.appending(path: Self.key(for: name), directoryHint: .isDirectory))
    }

    func allVersions() -> [BackupVersion] {
        children(root).flatMap(versions(in:))
    }

    private func versions(in directory: URL) -> [BackupVersion] {
        children(directory).compactMap { folder in
            guard let data = readSmallFile(folder.appending(path: "manifest.json"), limit: 1_048_576),
                  var version = try? Self.decoder.decode(BackupVersion.self, from: data) else { return nil }
            version.folder = folder
            return version
        }.sorted { $0.createdAt == $1.createdAt ? $0.id > $1.id : $0.createdAt > $1.createdAt }
    }

    /// Copies `folder` into a new backup and checks the copy's fingerprint.
    func save(_ folder: URL, name: String, fingerprint: String, reason: BackupVersion.Reason, pinned: Bool,
              receipt: InstallReceipt?, version: String?, lock: SkillsCLILockSnapshot? = nil) throws -> BackupVersion {
        let manager = FileManager.default
        let directory = root.appending(path: Self.key(for: name), directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let date = Date()
        // Milliseconds since 1970 sort correctly as text for the next few centuries.
        let prefix = fingerprint.dropFirst("sha256:".count).prefix(8)
        var id = "\(Int64(date.timeIntervalSince1970 * 1000))-\(prefix)"
        if exists(directory.appending(path: id)) { id += "-" + UUID().uuidString.prefix(4).lowercased() }
        let temporary = directory.appending(path: ".tmp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: temporary) }
        try manager.createDirectory(at: temporary, withIntermediateDirectories: false)
        let package = temporary.appending(path: "package", directoryHint: .isDirectory)
        try manager.copyItem(at: folder, to: package)
        try PackageScanner.removeExcludedEntries(in: package)
        let inventory = try PackageScanner.inventory(of: package)
        guard inventory.fingerprint == fingerprint else {
            throw AtlasError("The skill changed while Atlas was backing it up. Nothing was replaced. Try again.")
        }
        var backup = BackupVersion(
            id: Self.key(for: name) + "/" + id, skillName: name, originalPath: folder.path, fingerprint: fingerprint,
            createdAt: date, reason: reason, pinned: pinned, totalBytes: inventory.totalBytes, receipt: receipt, version: version, lock: lock
        )
        try Self.encoder.encode(backup).write(to: temporary.appending(path: "manifest.json"))
        let final = directory.appending(path: id, directoryHint: .isDirectory)
        guard renamex_np(temporary.path, final.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        backup.folder = final
        return backup
    }

    /// Keeps the newest `maxVersionsPerSkill` unpinned backups of each skill, then removes the oldest
    /// unpinned backups anywhere until the total fits `maxTotalBytes`. `keeping` is never removed.
    func prune(_ policy: BackupPolicy, keeping: Set<String> = []) {
        var removed: [BackupVersion] = []
        var all = allVersions()
        for (_, versions) in Dictionary(grouping: all, by: \.skillName) {
            let unpinned = versions.filter { !$0.pinned }.sorted { $0.createdAt > $1.createdAt }
            for version in unpinned.dropFirst(max(policy.maxVersionsPerSkill, 0)) where !keeping.contains(version.id) {
                removed.append(version)
            }
        }
        all.removeAll { version in removed.contains { $0.id == version.id } }
        var total = all.reduce(Int64(0)) { $0 + $1.totalBytes }
        for version in all.filter({ !$0.pinned && !keeping.contains($0.id) }).sorted(by: { $0.createdAt < $1.createdAt }) {
            guard total > policy.maxTotalBytes else { break }
            removed.append(version)
            total -= version.totalBytes
        }
        for version in removed { try? FileManager.default.removeItem(at: version.folder) }
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}

extension Library {
    var backups: BackupStore { BackupStore(root: stateDirectory.appending(path: "backups", directoryHint: .isDirectory)) }

    /// The Atlas receipt for a copy, when Atlas installed it and the folder is still the same one.
    public func receipt(for location: SkillLocation) -> InstallReceipt? {
        receipt(for: location, history: try? loadHistory())
    }

    func receipt(for location: SkillLocation, history: History?) -> InstallReceipt? {
        receipt(forFolder: location.folder, history: history)
    }

    /// The Atlas receipt for the skill folder at `folder`, when it's still the folder Atlas recorded.
    func receipt(forFolder folder: URL, history: History?) -> InstallReceipt? {
        guard let seen = history?.locations[folder.appending(path: "SKILL.md").path], let installation = seen.installation,
              seen.identity == FileIdentity(folder.resolvingSymlinksInPath()) else { return nil }
        return InstallReceipt(installation)
    }

    /// Saved versions of a skill, newest first.
    public func versionHistory(for location: SkillLocation) -> [BackupVersion] {
        backups.versions(for: location.manifest.name)
    }

    /// Backs up a copy on request.
    @discardableResult
    public func backUp(_ location: SkillLocation, pinned: Bool = false, policy: BackupPolicy = .standard) throws -> BackupVersion {
        try backUp(folder: replaceableFolder(location), name: location.manifest.name, reason: .manual, pinned: pinned, policy: policy)
    }

    /// Saves the skill folder at `folder` to Earlier Versions under `name`, with its install record
    /// and declared version, then prunes older backups.
    @discardableResult
    func backUp(folder: URL, name: String, reason: BackupVersion.Reason, pinned: Bool = false,
                policy: BackupPolicy = .standard) throws -> BackupVersion {
        let inventory = try PackageScanner.inventory(of: folder)
        guard let fingerprint = inventory.fingerprint else { throw AtlasError("Atlas can’t fingerprint this copy, so it can’t back it up.") }
        let backup = try backups.save(folder, name: name, fingerprint: fingerprint, reason: reason, pinned: pinned,
                                      receipt: receipt(forFolder: folder, history: try? loadHistory()),
                                      version: (try? inspect(folder: folder))?.version, lock: cliLockSnapshot(for: folder))
        backups.prune(policy, keeping: [backup.id])
        return backup
    }

    /// Restores `version` into `location`'s folder. The current package is backed up first, so a
    /// rollback can itself be undone. The swap is atomic: on any failure the current folder stays.
    /// A `skills` CLI lock entry that can't be updated never fails the restore; `lock` says why it
    /// was left alone.
    @discardableResult
    public func rollbackReportingLock(
        location: SkillLocation, to version: BackupVersion, policy: BackupPolicy = .standard
    ) throws -> RollbackOutcome {
        let target = location.folder.standardizedFileURL
        guard (try? PackageScanner.inventory(of: version.packageFolder).fingerprint) == version.fingerprint else {
            throw AtlasError("This backup is damaged: its files no longer match its fingerprint.")
        }
        var history = try loadHistory()
        let key = target.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        var current: BackupVersion?
        var oldFingerprint: String?
        if exists(target) {
            let folder = try replaceableFolder(location)
            let inventory = try PackageScanner.inventory(of: folder)
            guard let fingerprint = inventory.fingerprint else { throw AtlasError("Atlas can’t fingerprint the current copy.") }
            oldFingerprint = fingerprint
            if fingerprint == version.fingerprint { return RollbackOutcome(backup: nil, lock: .notTracked) }
            try inventory.validateReplacementTarget()
            current = try backups.save(folder, name: location.manifest.name, fingerprint: fingerprint, reason: .rollback,
                                       pinned: false, receipt: receipt(for: location), version: location.manifest.version,
                                       lock: cliLockSnapshot(for: folder))
        }
        let now = Date()
        let installed = previous?.identity == FileIdentity(target) ? previous?.installation : nil
        let restored = Installation(
            date: version.receipt?.installedAt ?? installed?.date ?? now,
            source: version.receipt?.source ?? installed?.source ?? version.originalPath,
            fingerprint: version.fingerprint, provenance: version.receipt?.provenance,
            updated: now, restoredFrom: version.id, installer: version.receipt?.originalInstaller
        )
        try replacePackage(at: target, with: version.packageFolder, expectedNew: version.fingerprint,
                           expectedOld: oldFingerprint, installation: restored, firstSeen: previous?.firstSeen ?? now,
                           history: &history)
        let lock = syncCLILock(afterRestoring: target, from: version)
        backups.prune(policy, keeping: Set([current?.id, version.id].compactMap { $0 }))
        return RollbackOutcome(backup: current, lock: lock)
    }

    /// The real folder to replace. Atlas never replaces a link; it asks for the original instead.
    func replaceableFolder(_ location: SkillLocation) throws -> URL {
        let folder = location.folder.standardizedFileURL
        let type = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.type] as? FileAttributeType
        guard type == .typeDirectory else {
            if type == .typeSymbolicLink {
                throw AtlasError("This copy is a link to \(abbreviate(location.resolvedFolder.path)). Update or restore the original folder instead.")
            }
            throw AtlasError("Atlas can’t find this copy at \(abbreviate(folder.path)). Refresh the library.")
        }
        return folder
    }

    /// Stages `source` next to `target`, checks it, records the receipt, then swaps it in with
    /// `RENAME_SWAP` (or `RENAME_EXCL` when `target` doesn't exist). If the folder that was swapped
    /// out isn't the one Atlas checked (`expectedOld`), it swaps back and fails. On every failure the
    /// original folder and history are left as they were.
    func replacePackage(
        at target: URL, with source: URL, expectedNew: String, expectedOld: String?,
        installation: Installation, firstSeen: Date, history: inout History, expectedOldIdentity: FileIdentity? = nil
    ) throws {
        let manager = FileManager.default
        let parent = target.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".atlas-update-\(UUID().uuidString)", directoryHint: .isDirectory)
        var cleanUp = true
        defer { if cleanUp { try? manager.removeItem(at: staging) } }
        try manager.copyItem(at: source, to: staging)
        try PackageScanner.removeExcludedEntries(in: staging)
        try validatePackage(staging)
        try PackageScanner.normalizePermissions(in: staging)
        let staged = try PackageScanner.inventory(of: staging)
        guard staged.limitMessage == nil, staged.fingerprint == expectedNew else {
            throw AtlasError("The new version changed after you reviewed it. Nothing was replaced. Review it again.")
        }
        guard let identity = FileIdentity(staging) else { throw AtlasError("Couldn’t verify the identity of the new folder.") }

        let key = target.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        let replacedIdentity = FileIdentity(target)
        history.locations[key] = Seen(identity: identity, firstSeen: firstSeen, installation: installation)
        try saveHistory(history)
        func restoreHistory() {
            history.locations[key] = previous
            try? saveHistory(history)
        }

        let flags = expectedOld == nil ? RENAME_EXCL : RENAME_SWAP
        guard renamex_np(staging.path, target.path, UInt32(flags)) == 0 else {
            let failure = errno
            restoreHistory()
            throw AtlasError("Atlas couldn’t replace the folder (\(String(cString: strerror(failure)))). Nothing was changed.")
        }
        if let expectedOld {
            // `staging` now holds what was at `target`. Make sure it's what Atlas backed up.
            guard let replaced = try? PackageScanner.inventory(of: staging),
                  replaced.fingerprint == expectedOld, !replaced.hasUnrestorableContents,
                  expectedOldIdentity == nil || FileIdentity(staging) == expectedOldIdentity else {
                if renamex_np(staging.path, target.path, UInt32(RENAME_SWAP)) != 0 {
                    cleanUp = false
                    restoreHistory()
                    throw AtlasError("The skill changed while Atlas was replacing it. The other version is at \(staging.path).")
                }
                restoreHistory()
                throw AtlasError("The skill changed while Atlas was replacing it. Nothing was replaced. Try again.")
            }
        }
        if syncLinkedReceipts(to: target, replacing: replacedIdentity, identity: identity, installation: installation, history: &history) {
            try? saveHistory(history)
        }
    }
}
