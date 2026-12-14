import Foundation

/// `skills-atlas.lock.json`: which skills a project expects, by path, source and fingerprint.
/// Meant to be committed with the project so teammates can check their copies match.
/// Deterministic (no timestamps, sorted), so it only changes when the skills change.
/// The format is documented in docs/ARCHITECTURE.md.
public struct ProjectLockfile: Codable, Equatable, Sendable {
    public static let fileName = "skills-atlas.lock.json"

    public struct Entry: Codable, Equatable, Sendable {
        public var name: String
        /// Skill folder relative to the project, such as `.claude/skills/review`.
        public var path: String
        /// Normalised source such as `github.com/owner/repo`, when known.
        public var source: String?
        public var fingerprint: String?
        public var version: String?
        public var agents: [String]
    }

    public var lockfileVersion: Int
    public var generator: String
    public var skills: [Entry]
}

public struct LockfileReport: Sendable {
    public enum Status: Equatable, Sendable {
        case matches
        case missing
        /// The copy exists but its package differs from the locked fingerprint.
        case modified(actual: String?)
        /// A skill in the project that the lockfile doesn't list.
        case unexpected
        /// Listed without a fingerprint, so Atlas can only confirm the folder exists.
        case unverified
    }

    public struct Item: Identifiable, Sendable {
        public var id: String { path }
        public let name: String
        public let path: String
        public let status: Status
    }

    /// An entry from the Skills CLI's `skills-lock.json`, which Atlas reads but never writes. Its
    /// hashes are git tree hashes, which Atlas can't compare with package fingerprints.
    public struct SkillsCLIItem: Identifiable, Sendable {
        public var id: String { name }
        public let name: String
        public let source: String
        public let present: Bool
    }

    public let items: [Item]
    public let skillsCLI: [SkillsCLIItem]
    public var hasDrift: Bool {
        items.contains { $0.status != .matches && $0.status != .unverified } || skillsCLI.contains { !$0.present }
    }
}

extension Library {
    /// Never replace a reviewed inventory with a partial walk.
    public func generateLockfile(project: URL, folderLimit: Int = 20_000) throws -> ProjectLockfile {
        let root = project.standardizedFileURL.path
        let walk = nestedScopes(root: project, maxDepth: 4, folderLimit: folderLimit)
        let inputs = walk.entries.map { ScanInput(project: $0.url) }
        let snapshot = scanBatch(inputs, including: { $0.scope == .project })
        if let issue = walk.issues.first ?? snapshot.catalog.issues.first {
            throw AtlasError("The project scan is incomplete at \(issue.path ?? root). \(issue.message)")
        }
        let entries = snapshot.catalog.skills.flatMap(\.locations).filter {
            $0.scope == .project && $0.folder.standardizedFileURL.path.hasPrefix(root + "/")
        }.map { location in
            ProjectLockfile.Entry(
                name: location.manifest.name, path: String(location.folder.standardizedFileURL.path.dropFirst(root.count + 1)),
                source: location.provenance, fingerprint: location.fingerprint, version: location.manifest.version,
                agents: location.agents.map(\.rawValue)
            )
        }.sorted { $0.path < $1.path }
        return ProjectLockfile(lockfileVersion: 1, generator: "Skills Atlas", skills: entries)
    }

    /// Writes `skills-atlas.lock.json` into the project folder. This changes a project file, so call
    /// it only when the person asks.
    @discardableResult
    public func writeLockfile(_ lockfile: ProjectLockfile, project: URL, replacing reviewed: ProjectLockfile? = nil) throws -> URL {
        guard exists(project) else { throw AtlasError("Atlas can’t find this project folder.") }
        let url = project.appending(path: ProjectLockfile.fileName)
        guard !isSymbolicLink(url) else { throw AtlasError("\(ProjectLockfile.fileName) is a link. Atlas won’t write through it.") }
        guard try generateLockfile(project: project) == lockfile, try readLockfile(project: project) == reviewed else {
            throw AtlasError("The project or its lockfile changed after review. Review the lockfile again.")
        }
        try PortableJSON.write(lockfile, to: url)
        return url
    }

    public func readLockfile(project: URL) throws -> ProjectLockfile? {
        guard let lock = try PortableJSON.read(ProjectLockfile.self, from: project.appending(path: ProjectLockfile.fileName)) else { return nil }
        guard lock.lockfileVersion == 1 else { throw AtlasError("\(ProjectLockfile.fileName) is from a newer version of Atlas.") }
        for entry in lock.skills {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: false)
            guard !entry.path.hasPrefix("/"), !parts.contains(".."), !parts.contains("") else {
                throw AtlasError("\(ProjectLockfile.fileName) lists a path outside the project: \(entry.path)")
            }
        }
        return lock
    }

    /// Compares the project with its lockfile and reports drift. Also reads the Skills CLI's
    /// `skills-lock.json`, when present, and checks each listed skill exists in `.agents/skills`.
    public func verifyLockfile(project: URL) throws -> LockfileReport {
        let current = try generateLockfile(project: project)
        let locked = try readLockfile(project: project)
        var items: [LockfileReport.Item] = []
        if let locked {
            let byPath = Dictionary(current.skills.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            for entry in locked.skills {
                let status: LockfileReport.Status
                if let actual = byPath[entry.path] {
                    if entry.fingerprint == nil { status = .unverified }
                    else if actual.fingerprint == entry.fingerprint { status = .matches }
                    else { status = .modified(actual: actual.fingerprint) }
                } else {
                    status = .missing
                }
                items.append(LockfileReport.Item(name: entry.name, path: entry.path, status: status))
            }
            let lockedPaths = Set(locked.skills.map(\.path))
            for entry in current.skills where !lockedPaths.contains(entry.path) {
                items.append(LockfileReport.Item(name: entry.name, path: entry.path, status: .unexpected))
            }
        }
        return LockfileReport(items: items, skillsCLI: lockfileSkillsCLIItems(project: project))
    }

    private struct SkillsCLILock: Decodable {
        struct Entry: Decodable { let source: String? }
        let skills: [String: Entry]
    }

    func lockfileSkillsCLIItems(project: URL) -> [LockfileReport.SkillsCLIItem] {
        guard let data = readSmallFile(project.appending(path: "skills-lock.json"), limit: 2 * 1024 * 1024),
              let lock = try? JSONDecoder().decode(SkillsCLILock.self, from: data)
        else { return [] }
        let root = discovery.installRoot(agent: .codex, project: project)
        return lock.skills.keys.sorted().compactMap { name in
            guard isInstallableSkillName(name) else { return nil }
            return LockfileReport.SkillsCLIItem(name: name, source: lock.skills[name]?.source ?? "",
                                                present: exists(root.appending(path: name).appending(path: "SKILL.md")))
        }
    }
}
