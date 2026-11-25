import Foundation

public enum DirectInstallRecommendation: Equatable, Sendable {
    case unrecorded, linked, plugin, pluginCache, iCloud
}

public enum SkillInstallAttribution: Equatable, Sendable {
    case atlas, atlasManaged, skillsCLI, iCloud
    case plugin(Agent), cache(Agent), builtIn(Agent), account(Agent)
}

public struct SkillInstallationDetails: Sendable {
    public let attribution: SkillInstallAttribution?
    public let recommendation: DirectInstallRecommendation?
}

extension Library {
    /// Uses install records and managed locations, never the readers of a personal folder, to attribute an installation.
    public func installationDetails(
        for locations: [SkillLocation], project: URL? = nil
    ) -> [String: SkillInstallationDetails] {
        let recordedFolders = Set(skillsCLIEntries(project: project).map {
            $0.folder.resolvingSymlinksInPath().standardizedFileURL.path
        })
        let originals = Dictionary(locations.lazy.filter { !$0.linked }.map {
            ($0.resolvedFolder.standardizedFileURL.path, $0)
        }, uniquingKeysWith: { first, _ in first })
        let history = locations.contains { $0.installedAt != nil } ? (try? loadHistory()) : nil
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
                attribution = Self.installAttribution(receipt: receipt, recordedByCLI: recordedFolders.contains(folder))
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

    private static func installAttribution(receipt: InstallReceipt?, recordedByCLI: Bool) -> SkillInstallAttribution? {
        switch receipt?.originalInstaller {
        case .iCloud: return .iCloud
        case .atlas: return .atlas
        case nil: break
        }
        if recordedByCLI { return .skillsCLI }
        // An update or rollback can create a receipt for a copy installed outside Atlas.
        return receipt == nil ? nil : .atlasManaged
    }
}
