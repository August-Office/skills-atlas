import Foundation

/// For each skill, which agents have it in which scope (personal or each project scope), with
/// fingerprints and versions so differing copies stand out. Built from a `ProjectCatalog`.
///
/// Only personal and project copies count. Plugins, plugin caches and account-synced skills aren't
/// managed per project, so they stay out of the matrix.
public struct AvailabilityMatrix: Sendable {
    public struct Key: Hashable, Sendable {
        public let agent: Agent
        public let scope: LibraryScope
    }

    public struct Copy: Identifiable, Hashable, Sendable {
        /// The `SkillLocation` id.
        public let id: String
        public let folder: URL
        public let fingerprint: String?
        public let version: String?
        public let hasLocalModifications: Bool
    }

    public struct Cell: Sendable {
        public let copies: [Copy]
        public var isPresent: Bool { !copies.isEmpty }
        /// Copies in this one cell differ from each other, such as `.claude/skills` and `.agents/skills`.
        public var differs: Bool { Set(copies.map { $0.fingerprint ?? "unknown:" + $0.id }).count > 1 }
    }

    public struct Row: Identifiable, Sendable {
        /// The `Skill` id.
        public let id: String
        public let name: String
        public let cells: [Key: Cell]
        /// Distinct package fingerprints across every cell.
        public let fingerprints: Set<String>
        public var differs: Bool { fingerprints.count > 1 }

        public func cell(agent: Agent, scope: LibraryScope) -> Cell? { cells[Key(agent: agent, scope: scope)] }

        /// Whether a scope's copy differs from the most common version of the skill.
        public func isOutlier(agent: Agent, scope: LibraryScope) -> Bool {
            guard differs, let cell = cell(agent: agent, scope: scope) else { return false }
            let counts = cells.values.flatMap(\.copies).reduce(into: [String: Int]()) { $0[$1.fingerprint ?? $1.id, default: 0] += 1 }
            guard let common = counts.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value })?.key else { return false }
            return cell.copies.contains { ($0.fingerprint ?? $0.id) != common }
        }
    }

    /// Columns: personal first, then each scanned project scope in project order.
    public let scopes: [LibraryScope]
    /// Agents that have at least one copy, in registry order.
    public let agents: [Agent]
    public let rows: [Row]

    public init(_ catalog: ProjectCatalog) {
        var rows: [Row] = []
        var agents = Set<Agent>()
        for skill in catalog.skills {
            var cells: [Key: [Copy]] = [:]
            var fingerprints = Set<String>()
            for location in skill.locations {
                guard let scope = catalog.scope(of: location) else { continue }
                let copy = Copy(id: location.id, folder: location.folder, fingerprint: location.fingerprint,
                                version: location.manifest.version, hasLocalModifications: location.hasLocalModifications)
                fingerprints.insert(location.fingerprint ?? "unknown:" + location.id)
                for agent in location.agents {
                    agents.insert(agent)
                    cells[Key(agent: agent, scope: scope), default: []].append(copy)
                }
            }
            guard !cells.isEmpty else { continue }
            rows.append(Row(id: skill.id, name: skill.displayName, cells: cells.mapValues { Cell(copies: $0) }, fingerprints: fingerprints))
        }
        self.rows = rows
        self.agents = agents.sorted()
        scopes = [.personal] + catalog.scopes.map(\.id)
    }
}

extension ProjectCatalog {
    public var availabilityMatrix: AvailabilityMatrix { AvailabilityMatrix(self) }
}
