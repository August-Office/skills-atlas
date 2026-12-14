import Foundation

public enum DirectInstallRecommendation: Equatable, Sendable {
    case unrecorded, linked, plugin, pluginCache, iCloud
}

public enum SkillInstallAttribution: Equatable, Sendable {
    case atlas, atlasManaged, skillsCLI, githubCLI, iCloud
    case plugin(Agent), cache(Agent), builtIn(Agent), account(Agent)
}

public struct SkillInstallationDetails: Sendable {
    public let attribution: SkillInstallAttribution?
    public let recommendation: DirectInstallRecommendation?
}

extension SkillLocation {
    public var canReinstallInPlace: Bool {
        (scope == .personal || scope == .project) && removalKind == .folder && !linked
            // A synced copy came from iCloud; reinstalling would record it as a direct install.
            && !isICloudCopy && !hasUncomparedContents
            && fingerprint != nil && manifest.warning == nil && isInstallableSkillName(manifest.name)
    }
}

extension Library {
    /// Makes a direct install from the reviewed local package while keeping its folder and a backup.
    public func reinstall(_ location: SkillLocation, reviewedFingerprint: String) throws {
        guard location.canReinstallInPlace, let removal = location.removal else {
            throw AtlasError("Choose a regular local copy to reinstall in place.")
        }
        let target = try replaceableFolder(location)
        guard removableItem(at: target) == removal else {
            throw AtlasError("This copy changed on disk. Refresh the library and try again.")
        }
        let inventory = try PackageScanner.inventory(of: target)
        guard inventory.fingerprint == reviewedFingerprint, location.fingerprint == reviewedFingerprint else {
            throw AtlasError("This copy changed after you reviewed it. Review it again before reinstalling.")
        }
        try inventory.validateReplacementTarget()

        var history = try loadHistory()
        guard history.iCloud?.values.contains(where: { $0.path == target.path && $0.removedLocally != true }) != true else {
            throw AtlasError("This copy now syncs through iCloud. Install a separate copy instead.")
        }
        let previous = history.locations[location.id]
        let receipt = receipt(for: location, history: history)
        let backup = try backups.save(target, name: location.manifest.name, fingerprint: reviewedFingerprint,
                                      reason: .overwrite, pinned: false, receipt: receipt,
                                      version: location.manifest.version, lock: cliLockSnapshot(for: target))
        let now = Date()
        let installation = Installation(date: now, source: receipt?.source ?? location.origin ?? target.path,
                                        fingerprint: reviewedFingerprint, provenance: receipt?.provenance,
                                        installer: .atlas)
        try replacePackage(at: target, with: target, expectedNew: reviewedFingerprint, expectedOld: reviewedFingerprint,
                           installation: installation, firstSeen: previous?.firstSeen ?? now, history: &history,
                           expectedOldIdentity: removal.identity)
        backups.prune(.standard, keeping: [backup.id])
    }

    /// Uses install records and managed locations, never the readers of a personal folder, to attribute an installation.
    public func installationDetails(
        for locations: [SkillLocation], project: URL? = nil
    ) -> [String: SkillInstallationDetails] {
        let history = locations.contains { $0.installedAt != nil } ? (try? loadHistory()) : nil
        return installationDetails(for: locations, project: project, history: history)
    }

    /// For callers that already hold the history, such as a scan.
    func installationDetails(
        for locations: [SkillLocation], project: URL?, history: History?, globalEntries: [SkillsCLILockEntry]? = nil
    ) -> [String: SkillInstallationDetails] {
        var entries = globalEntries ?? skillsCLIEntries()
        if let project {
            entries += SkillsCLILock.read(project.appending(path: "skills-lock.json"),
                                          installRoot: project.appending(path: ".agents/skills"), scope: .project)
        }
        let lockEntries = Dictionary(entries.map {
            ($0.folder.resolvingSymlinksInPath().standardizedFileURL.path, $0)
        }, uniquingKeysWith: { first, _ in first })
        let originals = Dictionary(locations.lazy.filter { !$0.linked }.map {
            ($0.resolvedFolder.standardizedFileURL.path, $0)
        }, uniquingKeysWith: { first, _ in first })
        var details: [String: SkillInstallationDetails] = [:]
        for location in locations {
            let agent = location.agents.count == 1 ? location.agents.first : nil
            let attribution: SkillInstallAttribution?
            let recommendation: DirectInstallRecommendation?
            switch location.scope {
            case .cache:
                attribution = agent.map(SkillInstallAttribution.cache)
                recommendation = .pluginCache
            case .plugin:
                attribution = agent.map(SkillInstallAttribution.plugin)
                recommendation = .plugin
            case .personal, .project:
                let folder = location.resolvedFolder.standardizedFileURL.path
                let original = location.linked ? originals[folder] : location
                let receipt = original.flatMap { self.receipt(for: $0, history: history) }
                attribution = Self.installAttribution(receipt: receipt, lockEntry: lockEntries[folder],
                                                      gitHubCLI: original?.gitHubCLI)
                recommendation = if location.linked {
                    .linked
                } else if receipt?.source == "iCloud Drive" {
                    .iCloud
                } else {
                    attribution == nil ? .unrecorded : nil
                }
            case .builtIn:
                attribution = agent.map(SkillInstallAttribution.builtIn)
                recommendation = nil
            case .account:
                attribution = agent.map(SkillInstallAttribution.account)
                recommendation = nil
            }
            details[location.id] = SkillInstallationDetails(attribution: attribution, recommendation: recommendation)
        }
        return details
    }

    private static func installAttribution(
        receipt: InstallReceipt?, lockEntry: SkillsCLILockEntry?, gitHubCLI: GitHubCLIRecord?
    ) -> SkillInstallAttribution? {
        switch receipt?.originalInstaller {
        case .iCloud: return .iCloud
        case .atlas: return .atlas
        case nil: break
        }
        // gh writes the Skills CLI's global lock too; an entry matching the SKILL.md record is gh's.
        if let lockEntry, gitHubCLI?.recorded(by: lockEntry) != true { return .skillsCLI }
        if gitHubCLI != nil { return .githubCLI }
        // An update or rollback can create a receipt for a copy installed outside Atlas.
        return receipt == nil ? nil : .atlasManaged
    }
}
