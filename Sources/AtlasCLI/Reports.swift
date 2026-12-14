import AtlasCore
import Foundation

/// Builds the plain output types from AtlasCore results.
enum Reports {
    static func rows(_ skills: [Skill]) -> [SkillRow] {
        skills.map { skill in
            SkillRow(
                id: skill.id, name: skill.manifest.name,
                sources: Set(skill.locations.compactMap(\.provenance)).sorted(),
                agents: skill.agents.map(\.rawValue), installedBy: skill.installers.map(\.name),
                copies: skill.locations.count, copiesDiffer: skill.hasDifferentPackages, uncheckedCopies: skill.packageComparison.uncheckedCopies
            )
        }.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    static func name(_ severity: FindingSeverity) -> String { severity.title.lowercased() }

    static func summary(_ report: HealthReport) -> HealthSummary {
        let items = report.items.map { item in
            HealthRow(
                id: item.id, kind: item.kind.rawValue, severity: name(item.severity), title: item.title,
                explanation: item.explanation, suggestion: item.suggestion, skills: item.skillIDs, paths: item.paths,
                findings: item.findings.map {
                    FindingRow(id: $0.id, rule: $0.rule.rawValue, severity: name($0.severity), title: $0.title, file: $0.file, line: $0.line)
                }
            )
        }.sorted { lhs, rhs in
            if lhs.level != rhs.level { return lhs.level > rhs.level }
            return (lhs.title, lhs.id) < (rhs.title, rhs.id)
        }
        return HealthSummary(packages: report.packageCount, items: items)
    }

    static func lock(project: URL, lockfilePresent: Bool, report: LockfileReport?) -> LockSummary {
        let items = (report?.items ?? []).map { item -> LockItemRow in
            var actual: String?
            let status: String
            switch item.status {
            case .matches: status = "matches"
            case .missing: status = "missing"
            case .modified(let fingerprint): status = "modified"; actual = fingerprint
            case .unexpected: status = "unexpected"
            case .unverified: status = "unverified"
            }
            return LockItemRow(name: item.name, path: item.path, status: status, actualFingerprint: actual)
        }
        return LockSummary(
            project: project.path, lockfile: ProjectLockfile.fileName, lockfilePresent: lockfilePresent,
            drift: !lockfilePresent || (report?.hasDrift ?? false), items: items,
            skillsCLI: (report?.skillsCLI ?? []).map { SkillsCLIRow(name: $0.name, source: $0.source, present: $0.present) }
        )
    }
}
