import Foundation

/// One distinct package among a skill's active copies, for choosing which version to keep.
public struct SkillVersionGroup: Identifiable, Sendable {
    public var id: String { fingerprint }
    public let fingerprint: String
    public let locations: [SkillLocation]
    /// The most recent modification date among the copies with this package.
    public var modifiedAt: Date? { locations.compactMap(\.modifiedAt).max() }
    public var manifestVersion: String? { locations.first?.manifest.version }
    /// A copy to read this version from: a real folder before a link.
    public var representative: SkillLocation { locations.first { !$0.linked } ?? locations[0] }
}

/// Why Atlas leaves a copy alone when making copies match.
public enum CopyMatchSkip: Sendable {
    case managed(SkillScope)
    case link
    case iCloud
    case unreadable
    case unrestorable

    public var explanation: String {
        switch self {
        case .managed(let scope): "\(scope.rawValue) copies are managed by their agent."
        case .link: "This copy is a link. Atlas changes the original folder instead."
        case .iCloud: "This copy syncs through iCloud Drive. Moving it would stop it syncing."
        case .unreadable: "Atlas couldn’t fingerprint this copy."
        case .unrestorable: "This copy contains Git metadata or files Atlas can’t restore."
        }
    }
}

public struct CopyMatchReport: Sendable {
    public var replaced: [SkillLocation] = []
    public var failed: [(location: SkillLocation, message: String)] = []
}

extension Skill {
    /// Comparable copies grouped by package, newest first, with unfingerprinted copies left out.
    public var versionGroups: [SkillVersionGroup] {
        var order: [String] = []
        var groups: [String: [SkillLocation]] = [:]
        for location in comparableLocations {
            guard let fingerprint = location.fingerprint else { continue }
            if groups[fingerprint] == nil { order.append(fingerprint) }
            groups[fingerprint, default: []].append(location)
        }
        return order.map { SkillVersionGroup(fingerprint: $0, locations: groups[$0]!) }
            .sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
    }

    /// Shared by the confirmation and the write so the count refers to the same destinations.
    public func replacementTargets(for source: SkillLocation) -> [SkillLocation] {
        guard let expected = source.fingerprint else { return [] }
        return activeLocations.filter { location in
            location.fingerprint != expected && location.resolvedFolder.standardizedFileURL != source.resolvedFolder.standardizedFileURL
                && Skill.matchSkip(location) == nil
        }
    }

    /// Why a copy can't be replaced, or nil when Atlas can replace it.
    ///
    /// Replacing a synced copy's files in place is safe: iCloud sync uploads a local change when the
    /// cloud copy hasn't changed, so the chosen version reaches the other Macs. Pass `movingFolders`
    /// when the folder itself would be moved, trashed or turned into a link, which would stop it syncing.
    public static func matchSkip(_ location: SkillLocation, movingFolders: Bool = false) -> CopyMatchSkip? {
        switch location.scope {
        case .personal, .project: break
        default: return .managed(location.scope)
        }
        if location.linked { return .link }
        if movingFolders, location.keepsFolderForICloud { return .iCloud }
        if location.fingerprint == nil { return .unreadable }
        if location.hasUncomparedContents { return .unrestorable }
        return nil
    }
}

extension Library {
    /// Replaces every replaceable copy of `skill` that differs from `source` with `source`'s package.
    /// Each copy is backed up first, so it can be restored from Earlier Versions.
    public func matchCopies(of skill: Skill, to source: SkillLocation, policy: BackupPolicy = .standard) throws -> CopyMatchReport {
        guard let expected = source.fingerprint,
              (try? PackageScanner.inventory(of: source.resolvedFolder))?.fingerprint == expected else {
            throw AtlasError("The chosen copy changed after Atlas scanned it. Refresh the library and try again.")
        }
        var report = CopyMatchReport()
        var backupIDs = Set<String>()
        let targets = skill.replacementTargets(for: source)
        for target in targets {
            do {
                let backup = try replace(target, with: source, fingerprint: expected)
                backupIDs.insert(backup.id)
                report.replaced.append(target)
            } catch {
                report.failed.append((target, error.localizedDescription))
            }
        }
        if !backupIDs.isEmpty { backups.prune(policy, keeping: backupIDs) }
        return report
    }

    private func replace(_ location: SkillLocation, with source: SkillLocation, fingerprint: String) throws -> BackupVersion {
        let folder = try replaceableFolder(location)
        let inventory = try PackageScanner.inventory(of: folder)
        guard let current = inventory.fingerprint, current == location.fingerprint else {
            throw AtlasError("This copy changed after Atlas scanned it. Refresh the library and try again.")
        }
        try inventory.validateReplacementTarget()
        let previousReceipt = receipt(for: location)
        let backup = try backups.save(folder, name: location.manifest.name, fingerprint: current, reason: .overwrite,
                                      pinned: location.hasLocalModifications, receipt: previousReceipt,
                                      version: location.manifest.version, lock: cliLockSnapshot(for: folder))
        var history = try loadHistory()
        let key = folder.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        let now = Date()
        let installation = Installation(
            date: previous?.installation?.date ?? now,
            source: source.resolvedFolder.path,
            fingerprint: fingerprint,
            provenance: nil,
            updated: now,
            restoredFrom: nil,
            installer: previousReceipt?.originalInstaller
        )
        try replacePackage(at: folder, with: source.resolvedFolder, expectedNew: fingerprint, expectedOld: current,
                           installation: installation, firstSeen: previous?.firstSeen ?? now, history: &history)
        return backup
    }
}
