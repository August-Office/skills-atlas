import Foundation

/// A local observation about a skill. Messages state only what Atlas checked.
public struct ActivityInsight: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        /// No explicit activation in the history Atlas read.
        case noObservedUsage
        /// Only inferred uses, such as a model reading `SKILL.md`.
        case onlyInferredUsage
        /// Logs record failed activations.
        case failedActivations
        /// Installed, but Atlas can't confirm an agent loads any copy.
        case availabilityUnconfirmed
        /// A copy Atlas installed has changed since.
        case localModifications
        /// One installed copy is read by more than one agent.
        case sharedInstallation
        /// Project copies differ from each other.
        case conflictingProjectVersions
    }

    public var id: String { kind.rawValue + ":" + skillID + (detail.map { ":" + $0 } ?? "") }
    public let kind: Kind
    public let skillID: String
    public let message: String
    /// Distinguishes several insights of one kind for a skill, such as the shared folder's path.
    public let detail: String?

    init(_ kind: Kind, _ skillID: String, _ message: String, detail: String? = nil) {
        self.kind = kind
        self.skillID = skillID
        self.message = message
        self.detail = detail
    }
}

public enum ActivityInsights {
    /// Insights for each skill. Pass a summary to include activity; without one, only installation
    /// facts are reported.
    public static func generate(skills: [Skill], summary: ActivitySummary? = nil) -> [ActivityInsight] {
        skills.flatMap { insights(for: $0, summary: summary) }
    }

    static func insights(for skill: Skill, summary: ActivitySummary?) -> [ActivityInsight] {
        var result: [ActivityInsight] = []
        let id = skill.id

        if let summary {
            let readers = Set(skill.activeLocations.flatMap(\.agents)).intersection(summary.scannedAgents)
            let counts = summary.usage[id]?.counts ?? ActivitySummary.Counts()
            if !readers.isEmpty, counts.observed == 0 {
                let names = list(readers.sorted().map(\.name))
                if counts.inferred > 0 {
                    result.append(ActivityInsight(.onlyInferredUsage, id,
                        "No explicit activation in available \(names) history. Atlas inferred \(times(counts.inferred)) from reads of its SKILL.md."))
                } else {
                    result.append(ActivityInsight(.noObservedUsage, id,
                        "\(ActivitySummary.noObservedUsageLabel) from \(names). It may still have been used in sessions Atlas can’t see."))
                }
            }
            if counts.failures > 0 {
                result.append(ActivityInsight(.failedActivations, id,
                    "\(counts.failures) recorded \(counts.failures == 1 ? "activation" : "activations") failed."))
            }
        }

        let active = skill.locations.filter { $0.scope != .cache }
        if !active.isEmpty, active.allSatisfy({ [.unknown, .disabled].contains($0.availability) }) {
            let message = active.allSatisfy { $0.availability == .disabled }
                ? "Installed, but every copy is turned off in its agent’s settings."
                : "Installed, but Atlas can’t confirm that any agent loads it."
            result.append(ActivityInsight(.availabilityUnconfirmed, id, message))
        }

        let modified = skill.locations.filter(\.hasLocalModifications)
        if !modified.isEmpty {
            result.append(ActivityInsight(.localModifications, id, modified.count == 1
                ? "One copy changed after Atlas installed it."
                : "\(modified.count) copies changed after Atlas installed them."))
        }

        for location in active where location.agents.count > 1 {
            let names = list(location.agents.sorted().map(\.name))
            result.append(ActivityInsight(.sharedInstallation, id,
                "\(names) read the same copy, so a change to it affects all of them.", detail: location.folder.path))
        }

        let project = skill.locations.filter { $0.scope == .project }
        let versions = PackageComparisonSummary(project.lazy.map(\.fingerprint)).fingerprints.count
        if versions > 1 {
            result.append(ActivityInsight(.conflictingProjectVersions, id,
                "This project contains \(versions) different versions of this skill."))
        }
        return result
    }

    private static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: ""
        case 1: names[0]
        case 2: names[0] + " and " + names[1]
        default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    private static func times(_ count: Int) -> String { count == 1 ? "1 use" : "\(count) uses" }
}
