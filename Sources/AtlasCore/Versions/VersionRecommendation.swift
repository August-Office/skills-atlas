import Foundation

public struct SkillVersionRecommendation: Sendable {
    public enum Reason: Sendable {
        case localEdits, newerVersion, agentCoverage, recentChanges, comparableCopy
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
              var winner = choices.first(where: { $0.reach == greatestReach }) else { return nil }
        let tied = choices.filter { $0.reach == greatestReach }
        // When every version declares a comparable version number, the highest one wins: the author
        // published it to replace the others, however many agents still read an older one.
        let newest = edited.isEmpty ? Self.highestDeclaredVersion(groups) : nil
        if let newest, let choice = choices.first(where: { $0.group.id == newest.id }) { winner = choice }
        let reason: SkillVersionRecommendation.Reason = if !edited.isEmpty {
            .localEdits
        } else if newest != nil {
            .newerVersion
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

    /// The group with the highest `version`, when every group has a distinct one made of numbers
    /// and dots (an optional leading `v` is fine). Nil otherwise.
    static func highestDeclaredVersion(_ groups: [SkillVersionGroup]) -> SkillVersionGroup? {
        guard groups.count > 1 else { return nil }
        let parsed = groups.map { group -> (SkillVersionGroup, [Int])? in
            guard var text = group.manifestVersion?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
            if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
            let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
            return (group, parts.map { $0! })
        }
        guard parsed.allSatisfy({ $0 != nil }) else { return nil }
        let versions = parsed.compactMap { $0 }
        func padded(_ parts: [Int], _ count: Int) -> [Int] { parts + Array(repeating: 0, count: max(0, count - parts.count)) }
        let width = versions.map(\.1.count).max() ?? 0
        let sorted = versions.sorted { padded($0.1, width).lexicographicallyPrecedes(padded($1.1, width)) }
        guard let top = sorted.last, let runnerUp = sorted.dropLast().last, padded(runnerUp.1, width) != padded(top.1, width) else { return nil }
        return top.0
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
