import Darwin
import Foundation

/// Where a copy lives, at the granularity people manage skills: their personal folders, or one
/// project (or a package inside a monorepo project).
public enum LibraryScope: Hashable, Codable, Sendable {
    case personal
    /// `subpath` is relative to the project folder; empty for the project root.
    case project(UUID, subpath: String)

    public var projectID: UUID? {
        if case .project(let id, _) = self { id } else { nil }
    }
}

/// A folder inside a project that has its own agent skill folders, such as `packages/web` with
/// `packages/web/.claude/skills`. The project root is always a scope.
public struct ProjectScope: Identifiable, Hashable, Sendable {
    public var id: LibraryScope { .project(projectID, subpath: relativePath) }
    public let projectID: UUID
    /// Relative to the project folder. Empty for the root.
    public let relativePath: String
    public let url: URL
    /// Agent skill folders found in this scope, relative to it, such as `.claude/skills`.
    public let skillFolders: [String]
}

/// A scan of the personal library and several projects, with every copy tagged by scope.
public struct ProjectCatalog: Sendable {
    public let catalog: Catalog
    /// Projects that were scanned.
    public let projects: [Project]
    /// Projects skipped because their folder isn't available, with what to do about it.
    public let unavailable: [ProjectStatus]
    public let scopes: [ProjectScope]
    let scopeByLocation: [String: LibraryScope]

    public var skills: [Skill] { catalog.skills }
    public var issues: [ScanIssue] { catalog.issues }

    /// Nil for copies outside personal and project folders, such as plugins and plugin caches.
    public func scope(of location: SkillLocation) -> LibraryScope? { scopeByLocation[location.id] }

    public func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }
}

/// Folders a monorepo walk never enters: dependencies, build output and caches.
let projectWalkSkippedNames: Set<String> = [
    "node_modules", "bower_components", "vendor", "Pods", "Carthage", "build", "dist", "out", "target",
    "DerivedData", "coverage", "venv", "__pycache__", "tmp"
]

extension Library {
    /// Relative skill folders agents read inside a project, such as `.claude/skills`.
    var projectSkillFolderPaths: [String] {
        var seen = Set<String>()
        return discovery.registry.all.flatMap(\.projectRoots).compactMap { rule -> String? in
            guard case .home(let path) = rule.location, seen.insert(path).inserted else { return nil }
            return path
        }.sorted()
    }

    /// The project root plus nested folders that hold agent skill folders, up to `maxDepth` levels
    /// below the root. Skips hidden folders, dependency and build folders, and links.
    public func projectScopes(_ project: Project, maxDepth: Int = 4) -> [ProjectScope] {
        nestedScopes(root: project.url, maxDepth: maxDepth).entries.map {
            ProjectScope(projectID: project.id, relativePath: $0.relativePath, url: $0.url, skillFolders: $0.folders)
        }
    }

    struct ScopeWalk {
        var entries: [(relativePath: String, url: URL, folders: [String])] = []
        var issues: [ScanIssue] = []

        mutating func unreadable(_ url: URL, _ error: Error) {
            issues.append(ScanIssue(.unreadableFolder, path: url.path,
                                    "Atlas couldn’t inspect this project folder. Check its permissions. \(error.localizedDescription)"))
        }
    }

    func nestedScopes(root: URL, maxDepth: Int, excluding: Set<String> = [], folderLimit: Int = 20_000) -> ScopeWalk {
        let manager = FileManager.default
        let skillPaths = projectSkillFolderPaths
        let root = root.standardizedFileURL
        var result = ScopeWalk()
        var queue: [(URL, String, Int)] = [(root, "", 0)]
        var next = 0
        var truncated = false
        while next < queue.count {
            let (folder, relative, depth) = queue[next]
            next += 1
            // An inaccessible parent is one problem, regardless of how many agents
            // could have a skills directory underneath it.
            guard access(folder.path, R_OK | X_OK) == 0 else {
                let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                result.unreadable(folder, error)
                if depth == 0 { result.entries.append((relative, folder, [])) }
                continue
            }
            let found = skillPaths.filter { path in
                let url = folder.appending(path: path, directoryHint: .isDirectory)
                var info = stat()
                if stat(url.path, &info) == 0 { return info.st_mode & S_IFMT == S_IFDIR }
                let failure = errno
                if failure == ENOENT, let mode = fileMode(url), mode & S_IFMT == S_IFLNK {
                    result.issues.append(ScanIssue(.brokenLink, path: url.path, "The skills folder link has no target. Restore or remove it."))
                } else if failure != ENOENT && failure != ENOTDIR {
                    result.unreadable(url, POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO))
                }
                return false
            }
            if depth == 0 || !found.isEmpty { result.entries.append((relative, folder, found)) }
            guard depth < maxDepth else { continue }
            let names: [String]
            do { names = try manager.contentsOfDirectory(atPath: folder.path) }
            catch { result.unreadable(folder, error); continue }
            for name in names.sorted() where !name.hasPrefix(".") && !projectWalkSkippedNames.contains(name) {
                let child = folder.appending(path: name, directoryHint: .isDirectory)
                guard !excluding.contains(child.path) else { continue }
                do {
                    guard try manager.attributesOfItem(atPath: child.path)[.type] as? FileAttributeType == .typeDirectory else { continue }
                } catch { result.unreadable(child, error); continue }
                // A skill package is not a project; don't look inside skills.
                if exists(child.appending(path: "SKILL.md")) { continue }
                guard queue.count < max(1, folderLimit) else { truncated = true; break }
                queue.append((child, relative.isEmpty ? name : relative + "/" + name, depth + 1))
            }
        }
        if truncated {
            result.issues.append(ScanIssue(.tooManyFolders, path: root.path,
                                           "Atlas reached the project limit of \(folderLimit) folders. Scan smaller subprojects separately."))
        }
        return result
    }

    /// Scans the personal library and every available project in one catalog. Each project copy
    /// is tagged with its project's id, and nested monorepo scopes are scanned when `includeNested`.
    /// Unavailable projects are skipped and reported in `unavailable`.
    public func scan(projects: [Project], includeNested: Bool = true, nestedDepth: Int = 4,
                     includePluginCache: Bool = false, iCloudEnabled: Bool = false, folderLimit: Int = 20_000) -> ProjectCatalog {
        var issues: [ScanIssue] = []
        var scanned: [Project] = []
        var unavailable: [ProjectStatus] = []
        var scopes: [ProjectScope] = []
        for project in projects {
            let availability = availability(of: project)
            guard availability.isAvailable else {
                unavailable.append(ProjectStatus(project: project, availability: availability))
                continue
            }
            scanned.append(project)
        }

        // Establish ownership before walking. A separately saved subproject owns its
        // subtree in either sidebar order. Preserve the chosen path for display and receipts.
        let roots = scanned.map { $0.url.resolvingSymlinksInPath().standardizedFileURL.path }
        for (project, root) in zip(scanned, roots) {
            let folder = project.url.standardizedFileURL
            let boundaries = Set(roots.compactMap { other -> String? in
                guard other.hasPrefix(root + "/") else { return nil }
                return folder.path + other.dropFirst(root.count)
            })
            let walk = includeNested
                ? nestedScopes(root: folder, maxDepth: nestedDepth, excluding: boundaries, folderLimit: folderLimit)
                : ScopeWalk(entries: [("", folder, [])])
            issues += walk.issues
            scopes += walk.entries.map {
                ProjectScope(projectID: project.id, relativePath: $0.relativePath, url: $0.url, skillFolders: $0.folders)
            }
        }
        let inputs = [ScanInput(project: nil)] + scopes.map { ScanInput(project: $0.url, scope: $0.id) }
        let snapshot = scanBatch(inputs, includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled)
        return ProjectCatalog(
            catalog: Catalog(skills: snapshot.catalog.skills, issues: issues + snapshot.catalog.issues),
            projects: scanned, unavailable: unavailable, scopes: scopes, scopeByLocation: snapshot.scopes
        )
    }
}
