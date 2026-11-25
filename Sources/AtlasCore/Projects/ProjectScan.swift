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

    public func scopeURL(_ scope: LibraryScope) -> URL? {
        scopes.first { $0.id == scope }?.url
    }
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
        nestedScopes(root: project.url, maxDepth: maxDepth).map {
            ProjectScope(projectID: project.id, relativePath: $0.relativePath, url: $0.url, skillFolders: $0.folders)
        }
    }

    func nestedScopes(root: URL, maxDepth: Int) -> [(relativePath: String, url: URL, folders: [String])] {
        let manager = FileManager.default
        let skillPaths = projectSkillFolderPaths
        let root = root.standardizedFileURL
        var result: [(relativePath: String, url: URL, folders: [String])] = []
        var queue: [(URL, String, Int)] = [(root, "", 0)]
        var next = 0
        while next < queue.count, next < 20_000 {
            let (folder, relative, depth) = queue[next]
            next += 1
            let found = skillPaths.filter {
                (try? folder.appending(path: $0, directoryHint: .isDirectory).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if depth == 0 || !found.isEmpty { result.append((relative, folder, found)) }
            guard depth < maxDepth,
                  let names = try? manager.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names.sorted() where !name.hasPrefix(".") && !projectWalkSkippedNames.contains(name) {
                let child = folder.appending(path: name, directoryHint: .isDirectory)
                guard let type = (try? manager.attributesOfItem(atPath: child.path))?[.type] as? FileAttributeType,
                      type == .typeDirectory else { continue }
                // A skill package is not a project; don't look inside skills.
                if exists(child.appending(path: "SKILL.md")) { continue }
                queue.append((child, relative.isEmpty ? name : relative + "/" + name, depth + 1))
            }
        }
        return result
    }

    /// Scans the personal library and every available project in one catalog. Each project copy
    /// is tagged with its project's id, and nested monorepo scopes are scanned when `includeNested`.
    /// Unavailable projects are skipped and reported in `unavailable`.
    public func scan(projects: [Project], includeNested: Bool = true, nestedDepth: Int = 4,
                     includePluginCache: Bool = false, iCloudEnabled: Bool = false) -> ProjectCatalog {
        let personal = scan(project: nil, includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled)
        var locations: [SkillLocation] = []
        var seen = Set<String>()
        var issues: [ScanIssue] = []
        var seenIssues = Set<String>()
        var scopeByLocation: [String: LibraryScope] = [:]
        func take(_ catalog: Catalog, scope: (SkillLocation) -> (LibraryScope, UUID?)?) {
            for issue in catalog.issues where seenIssues.insert(issue.id).inserted { issues.append(issue) }
            for skill in catalog.skills {
                for var location in skill.locations where seen.insert(location.id).inserted {
                    if location.scope == .personal { scopeByLocation[location.id] = .personal }
                    if let (libraryScope, projectID) = scope(location) {
                        location.projectID = projectID
                        scopeByLocation[location.id] = libraryScope
                    }
                    locations.append(location)
                }
            }
        }
        take(personal) { _ in nil }
        // Project scans would otherwise walk every personal root again, once per scope.
        let personalRoots = Set(discovery.roots(project: nil, includePluginCache: includePluginCache).map(\.url.path))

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
            let projectScopes = includeNested
                ? projectScopes(project, maxDepth: nestedDepth)
                : [ProjectScope(projectID: project.id, relativePath: "", url: project.url.standardizedFileURL, skillFolders: [])]
            scopes += projectScopes
            // Deepest scope first, so a nested package wins over the root for its own copies.
            let byDepth = projectScopes.sorted { $0.url.path.count > $1.url.path.count }
            for projectScope in projectScopes {
                let catalog = scan(project: projectScope.url, includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled) {
                    !personalRoots.contains($0.url.path)
                }
                take(catalog) { location in
                    guard location.scope == .project else { return nil }
                    let path = location.folder.standardizedFileURL.path
                    guard let owner = byDepth.first(where: { path.hasPrefix($0.url.path + "/") }) else { return nil }
                    return (owner.id, project.id)
                }
            }
        }
        return ProjectCatalog(
            catalog: Catalog(skills: SkillGrouping.group(locations), issues: issues),
            projects: scanned, unavailable: unavailable, scopes: scopes, scopeByLocation: scopeByLocation
        )
    }
}
