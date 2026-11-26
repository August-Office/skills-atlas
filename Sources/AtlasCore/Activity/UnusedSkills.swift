import Foundation

public struct UnusedSkillSuggestion: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let lastUsed: Date?
    public let locationIDs: [String]

    public init(skill: Skill, lastUsed: Date?) {
        id = skill.id
        name = skill.displayName
        self.lastUsed = lastUsed
        locationIDs = skill.activeLocations.filter { $0.scope == .personal && $0.canRemove && !$0.linked }.map(\.id)
    }
}

public struct UnusedSkillsSummary: Sendable, Equatable {
    public let scannedAt: Date
    public let suggestions: [UnusedSkillSuggestion]
    public let explanation: String

    public var count: Int { suggestions.count }
}

public enum UnusedSkillSuggestions {
    public static let minimumHistoryDays = 30
    public static let unusedThresholdDays = 90
    public static let recentInstallDays = 30

    /// Personal skills with no observed use in 90+ days, when history spans at least 30 days.
    public static func summarize(
        skills: [Skill],
        summary: ActivitySummary,
        scannedAt: Date,
        now: Date = AtlasClock.now
    ) -> UnusedSkillsSummary? {
        let days = summary.daily()
        guard let oldest = days.first?.day,
              now.timeIntervalSince(oldest) >= Double(minimumHistoryDays) * 86_400 else { return nil }
        let cutoff = now.addingTimeInterval(-Double(unusedThresholdDays) * 86_400)
        let installCutoff = now.addingTimeInterval(-Double(recentInstallDays) * 86_400)

        var suggested: [UnusedSkillSuggestion] = []
        for skill in skills where qualifies(skill, installCutoff: installCutoff) {
            let usage = summary.usage[skill.id]?.counts
            let last = usage?.lastUsed
            let observed = usage?.observed ?? 0
            let unused = observed == 0 || (last.map { $0 < cutoff } ?? true)
            guard unused, !suggested.contains(where: { $0.id == skill.id }) else { continue }
            let entry = UnusedSkillSuggestion(skill: skill, lastUsed: last)
            guard !entry.locationIDs.isEmpty else { continue }
            suggested.append(entry)
        }
        guard !suggested.isEmpty else { return nil }
        let date = scannedAt.formatted(date: .abbreviated, time: .omitted)
        let explanation = "Based on agent history Atlas read on \(date); agents that don't keep history can't be counted."
        return UnusedSkillsSummary(scannedAt: scannedAt, suggestions: suggested.sorted { $0.name < $1.name }, explanation: explanation)
    }

    private static func qualifies(_ skill: Skill, installCutoff: Date) -> Bool {
        guard !skill.isCacheOnly else { return false }
        let personal = skill.activeLocations.filter { $0.scope == .personal }
        guard !personal.isEmpty else { return false }
        guard !personal.contains(where: { [.builtIn, .plugin, .cache, .account].contains($0.scope) }) else { return false }
        if let installed = skill.latestInstall, installed > installCutoff { return false }
        return true
    }
}