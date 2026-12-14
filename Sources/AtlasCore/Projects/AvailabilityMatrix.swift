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
        fileprivate let resolvedFolder: URL
        public let fingerprint: String?
        public let version: String?
        public let hasLocalModifications: Bool
    }

    public struct Cell: Sendable {
        public let copies: [Copy]
        public var isPresent: Bool { !copies.isEmpty }
        /// Copies in this one cell differ from each other, such as `.claude/skills` and `.agents/skills`.
        public var differs: Bool { PackageComparisonSummary(copies.lazy.map(\.fingerprint)).differs }
    }

    public struct Row: Identifiable, Sendable {
        /// The `Skill` id.
        public let id: String
        public let name: String
        public let cells: [Key: Cell]
        public let comparison: PackageComparisonSummary
        public var fingerprints: Set<String> { comparison.fingerprints }
        public var differs: Bool { comparison.differs }
        /// Nil on a tie. No version gets priority based on its hash.
        public let mostCommonFingerprint: String?

        fileprivate init(id: String, name: String, cells: [Key: Cell]) {
            self.id = id
            self.name = name
            self.cells = cells
            // A folder may appear in many agent columns and through several symlinks.
            var seen = Set<URL>()
            var counts: [String: Int] = [:]
            var digests: [String?] = []
            for cell in cells.values {
                for copy in cell.copies where seen.insert(copy.resolvedFolder).inserted {
                    digests.append(copy.fingerprint)
                    if let fingerprint = copy.fingerprint { counts[fingerprint, default: 0] += 1 }
                }
            }
            comparison = PackageComparisonSummary(digests)
            let maximum = counts.values.max()
            let leaders = counts.filter { $0.value == maximum }
            mostCommonFingerprint = leaders.count == 1 ? leaders.first?.key : nil
        }

        public func cell(agent: Agent, scope: LibraryScope) -> Cell? { cells[Key(agent: agent, scope: scope)] }

        /// With no unique leader, mark every verified participant in a difference.
        public func isOutlier(agent: Agent, scope: LibraryScope) -> Bool {
            guard differs, let cell = cell(agent: agent, scope: scope) else { return false }
            return cell.copies.contains { $0.fingerprint != nil && $0.fingerprint != mostCommonFingerprint }
        }
    }

    /// The filter, badges and explanations must all describe the same visible copies.
    public func rows(for agent: Agent?) -> [Row] {
        guard let agent else { return rows }
        return rows.compactMap { row in
            let cells = row.cells.filter { $0.key.agent == agent }
            return cells.isEmpty ? nil : Row(id: row.id, name: row.name, cells: cells)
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
            for location in skill.locations {
                guard let scope = catalog.scope(of: location) else { continue }
                let copy = Copy(id: location.id, folder: location.folder, resolvedFolder: location.resolvedFolder,
                                fingerprint: location.fingerprint,
                                version: location.manifest.version, hasLocalModifications: location.hasLocalModifications)
                for agent in location.agents {
                    agents.insert(agent)
                    cells[Key(agent: agent, scope: scope), default: []].append(copy)
                }
            }
            guard !cells.isEmpty else { continue }
            rows.append(Row(id: skill.id, name: skill.displayName, cells: cells.mapValues { Cell(copies: $0) }))
        }
        self.rows = rows
        self.agents = agents.sorted()
        scopes = [.personal] + catalog.scopes.map(\.id)
    }
}

extension ProjectCatalog {
    public var availabilityMatrix: AvailabilityMatrix { AvailabilityMatrix(self) }
}
