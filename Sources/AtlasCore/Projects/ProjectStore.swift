import Foundation

/// A project folder the person added to Atlas. Projects persist in `projects.json` in the Atlas
/// state folder, in the order the person arranged them.
public struct Project: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    /// The folder as the person chose it, standardised but with links left as chosen.
    public var path: String
    /// Bookmark data for the folder. The app may store a security-scoped bookmark here; Atlas
    /// creates a plain one when none is given and uses it only to find a folder that moved.
    public var bookmark: Data?
    /// Optional sidebar group, such as "Client work".
    public var group: String?
    public var tags: [String]
    public let addedAt: Date
    public var isPinned: Bool

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    public init(id: UUID = UUID(), name: String, path: String, bookmark: Data? = nil, group: String? = nil,
                tags: [String] = [], addedAt: Date = Date(), isPinned: Bool = false) {
        self.id = id
        self.name = name
        self.path = path
        self.bookmark = bookmark
        self.group = group
        self.tags = tags
        self.addedAt = addedAt.wholeSeconds
        self.isPinned = isPinned
    }
}

/// Whether a saved project's folder can be scanned, and what the person can do if not.
public enum ProjectAvailability: Hashable, Sendable {
    case available
    /// The saved path is gone, but the folder's bookmark resolves to a new location.
    case moved(to: URL)
    /// The folder is on a volume that isn't mounted, such as an external drive.
    case volumeUnmounted(name: String)
    /// Nothing exists at the saved path.
    case missing
    /// Something other than a folder exists at the saved path.
    case notAFolder
    /// The folder exists but Atlas can't read it.
    case unreadable

    public var isAvailable: Bool { self == .available }

    /// A sentence for the person, ending with what to do next.
    public var message: String {
        switch self {
        case .available: "Available."
        case .moved(let url): "This folder moved to \(abbreviate(url.path)). Use the new location, or locate the folder again."
        case .volumeUnmounted(let name): "This folder is on “\(name)”, which isn’t connected. Connect the drive, or locate the folder again."
        case .missing: "Atlas can’t find this folder. It may have been moved, renamed or deleted. Locate it, or remove the project."
        case .notAFolder: "Something other than a folder is at this path. Locate the project folder, or remove the project."
        case .unreadable: "Atlas doesn’t have permission to read this folder. Check its permissions in Finder, or locate it again."
        }
    }

    public var recoveryActions: [ProjectRecovery] {
        switch self {
        case .available: []
        case .moved(let url): [.useMovedLocation(url), .locate, .remove]
        case .volumeUnmounted: [.connectVolume, .locate, .remove]
        case .missing, .notAFolder: [.locate, .remove]
        case .unreadable: [.locate, .remove]
        }
    }
}

public enum ProjectRecovery: Hashable, Sendable {
    /// Call `relocateProject(_:to:)` with this URL.
    case useMovedLocation(URL)
    /// Ask the person to choose the folder, then call `relocateProject(_:to:)`.
    case locate
    /// Ask the person to connect the drive, then check again.
    case connectVolume
    /// Call `removeProject(_:)`. Removes the project from Atlas only; the folder is untouched.
    case remove
}

public struct ProjectStatus: Identifiable, Hashable, Sendable {
    public var id: UUID { project.id }
    public let project: Project
    public let availability: ProjectAvailability
}

struct ProjectList: Codable {
    var version = 1
    var projects: [Project] = []
    /// Set once the app's old single `projectFolder` preference has been folded in.
    var legacyMigrated = false
}

extension Library {
    var projectsFile: URL { stateDirectory.appending(path: "projects.json") }

    func loadProjectList() throws -> ProjectList {
        guard let list = try PortableJSON.read(ProjectList.self, from: projectsFile) else { return ProjectList() }
        guard list.version == 1 else { throw AtlasError("projects.json is from a newer version of Atlas.") }
        return list
    }

    func saveProjectList(_ list: ProjectList) throws {
        try PortableJSON.write(list, to: projectsFile)
    }

    /// Saved projects in the person's order. Throws when `projects.json` exists but can't be read,
    /// so a damaged file is never silently replaced.
    public func projects() throws -> [Project] {
        try loadProjectList().projects
    }

    public func projectStatuses() throws -> [ProjectStatus] {
        try projects().map { ProjectStatus(project: $0, availability: availability(of: $0)) }
    }

    /// Adds a project folder. Pass the app's security-scoped bookmark when it has one.
    @discardableResult
    public func addProject(folder: URL, name: String? = nil, bookmark: Data? = nil, group: String? = nil,
                           tags: [String] = []) throws -> Project {
        var list = try loadProjectList()
        let project = try newProject(folder: folder, name: name, bookmark: bookmark, group: group, tags: tags, in: list)
        list.projects.append(project)
        try saveProjectList(list)
        return project
    }

    private func newProject(folder: URL, name: String?, bookmark: Data?, group: String?, tags: [String],
                            in list: ProjectList) throws -> Project {
        let url = folder.standardizedFileURL
        guard url.path != "/" else { throw AtlasError("Choose a project folder, not the whole disk.") }
        let key = url.resolvingSymlinksInPath().path
        if let existing = list.projects.first(where: { $0.url.resolvingSymlinksInPath().path == key }) {
            throw AtlasError("“\(existing.name)” already uses this folder.")
        }
        let title = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Project(
            name: title.flatMap { $0.isEmpty ? nil : $0 } ?? url.lastPathComponent,
            path: url.path,
            bookmark: bookmark ?? (try? url.bookmarkData(options: [])),
            group: group, tags: tags
        )
    }

    /// Changes a project's name, group, tags or pin. The id and folder can't change here; use
    /// `relocateProject(_:to:)` for the folder.
    public func updateProject(_ project: Project) throws {
        var list = try loadProjectList()
        guard let index = list.projects.firstIndex(where: { $0.id == project.id }) else {
            throw AtlasError("This project is no longer in Atlas.")
        }
        var updated = list.projects[index]
        let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AtlasError("Give the project a name.") }
        updated.name = name
        updated.group = project.group?.isEmpty == true ? nil : project.group
        updated.tags = project.tags
        updated.isPinned = project.isPinned
        list.projects[index] = updated
        try saveProjectList(list)
    }

    public func renameProject(_ id: UUID, to name: String) throws {
        guard var project = try projects().first(where: { $0.id == id }) else { throw AtlasError("This project is no longer in Atlas.") }
        project.name = name
        try updateProject(project)
    }

    /// Removes a project from Atlas. Its folder and skills are not touched.
    public func removeProject(_ id: UUID) throws {
        var list = try loadProjectList()
        list.projects.removeAll { $0.id == id }
        try saveProjectList(list)
    }

    /// Puts projects in the given order. Ids not listed keep their relative order after the listed ones.
    public func reorderProjects(_ ids: [UUID]) throws {
        var list = try loadProjectList()
        let rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        list.projects = list.projects.enumerated().sorted { lhs, rhs in
            (rank[lhs.element.id] ?? ids.count + lhs.offset) < (rank[rhs.element.id] ?? ids.count + rhs.offset)
        }.map(\.element)
        try saveProjectList(list)
    }

    /// Points a project at a new folder, keeping its id, name and settings.
    public func relocateProject(_ id: UUID, to folder: URL, bookmark: Data? = nil) throws {
        var list = try loadProjectList()
        guard let index = list.projects.firstIndex(where: { $0.id == id }) else { throw AtlasError("This project is no longer in Atlas.") }
        let url = folder.standardizedFileURL
        let key = url.resolvingSymlinksInPath().path
        if let other = list.projects.first(where: { $0.id != id && $0.url.resolvingSymlinksInPath().path == key }) {
            throw AtlasError("“\(other.name)” already uses this folder.")
        }
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw AtlasError("Choose a folder that exists.")
        }
        list.projects[index].path = url.path
        list.projects[index].bookmark = bookmark ?? (try? url.bookmarkData(options: []))
        try saveProjectList(list)
    }

    /// Folds the app's old single-project preference into the project list, once. The app reads
    /// `UserDefaults` and passes the value; Atlas keeps no preferences of its own. A folder that no
    /// longer exists is still added, so the person sees it as unavailable rather than losing it.
    /// Returns the project added, or nil when there was nothing to migrate.
    @discardableResult
    public func migrateLegacyProjectFolder(_ path: String?) throws -> Project? {
        var list = try loadProjectList()
        guard !list.legacyMigrated else { return nil }
        list.legacyMigrated = true
        var added: Project?
        if let path, path.hasPrefix("/"),
           let project = try? newProject(folder: URL(fileURLWithPath: path, isDirectory: true), name: nil, bookmark: nil,
                                         group: nil, tags: [], in: list) {
            list.projects.append(project)
            added = project
        }
        try saveProjectList(list)
        return added
    }

    public func availability(of project: Project) -> ProjectAvailability {
        let manager = FileManager.default
        let url = project.url
        var isDirectory: ObjCBool = false
        if manager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else { return .notAFolder }
            return manager.isReadableFile(atPath: url.path) && manager.isExecutableFile(atPath: url.path) ? .available : .unreadable
        }
        let components = url.pathComponents
        if components.count > 2, components[1] == "Volumes", !manager.fileExists(atPath: "/Volumes/" + components[2]) {
            return .volumeUnmounted(name: components[2])
        }
        if let bookmark = project.bookmark, let moved = Self.resolve(bookmark),
           moved.standardizedFileURL.path != url.path,
           (try? moved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return .moved(to: moved.standardizedFileURL)
        }
        return .missing
    }

    private static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        for options: URL.BookmarkResolutionOptions in [[.withoutUI, .withoutMounting], [.withoutUI, .withoutMounting, .withSecurityScope]] {
            if let url = try? URL(resolvingBookmarkData: bookmark, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) {
                return url
            }
        }
        return nil
    }
}
