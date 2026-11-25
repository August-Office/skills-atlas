import Foundation

public struct SkillVersionRecommendation: Sendable {
    public enum Reason: Sendable {
        case localEdits, agentCoverage, recentChanges, comparableCopy
    }

    public let version: SkillVersionGroup
    public let reason: Reason
    public let hasCompetingLocalEdits: Bool
    /// The personal copies that can be removed, keyed by location ID, with the identical copy to retain.
    public let removableCopies: [String: SkillLocation]
}

extension Skill {
    public var versionRecommendation: SkillVersionRecommendation? {
        let groups = versionGroups
        let edited = groups.filter { $0.locations.contains(where: \.hasLocalModifications) }
        let choices = (edited.isEmpty ? groups : edited).map { group in
            (group: group, reach: Set(group.locations.filter(\.isVisibleToAgents).flatMap(\.agents)).count)
        }
        guard let greatestReach = choices.map(\.reach).max(),
              let winner = choices.first(where: { $0.reach == greatestReach }) else { return nil }
        let tied = choices.filter { $0.reach == greatestReach }
        let reason: SkillVersionRecommendation.Reason = if !edited.isEmpty {
            .localEdits
        } else if tied.count == 1, choices.count > 1 {
            .agentCoverage
        } else if let date = winner.group.modifiedAt, let runnerUp = tied.dropFirst().first,
                  date > (runnerUp.group.modifiedAt ?? .distantPast) {
            .recentChanges
        } else {
            .comparableCopy
        }

        var removable: [String: SkillLocation] = [:]
        for group in groups {
            let eligible = group.locations.filter(isRedundantRemovalCandidate)
            let candidateIDs = Set(eligible.map(\.id))
            var retained = group.locations.filter { !candidateIDs.contains($0.id) }
            // Test against retained copies only so all recommendations can be taken together.
            for copy in eligible.sorted(by: { $0.agents.count > $1.agents.count }) {
                if let keeper = retained.first(where: { $0.providesSamePersonalAccess(as: copy) }) {
                    removable[copy.id] = keeper
                } else {
                    retained.append(copy)
                }
            }
        }
        return SkillVersionRecommendation(version: winner.group, reason: reason, hasCompetingLocalEdits: edited.count > 1,
                                          removableCopies: removable)
    }

    private func isRedundantRemovalCandidate(_ copy: SkillLocation) -> Bool {
        guard copy.isVisibleToAgents, copy.scope == .personal, copy.removalKind == .folder, !copy.linked,
              !copy.hasLocalModifications, !copy.hasUncomparedContents, !copy.isICloudCopy, !copy.isICloudManaged else { return false }
        let folder = copy.folder.standardizedFileURL.path
        let prefix = folder + "/"
        return !locations.contains { other in
            guard other.id != copy.id else { return false }
            let target = other.resolvedFolder.standardizedFileURL.path
            return other.folder.standardizedFileURL.path.hasPrefix(prefix)
                || (other.linked && (target == folder || target.hasPrefix(prefix)))
        }
    }
}

private extension SkillLocation {
    var isVisibleToAgents: Bool {
        !agents.isEmpty && (availability == .available || availability == .enabled)
    }

    func providesSamePersonalAccess(as copy: SkillLocation) -> Bool {
        scope == .personal && !linked && !hasUncomparedContents && availability == copy.availability && namespace == copy.namespace
            && folder.lastPathComponent == copy.folder.lastPathComponent
            && Set(copy.agents).isSubset(of: agents)
    }
}
