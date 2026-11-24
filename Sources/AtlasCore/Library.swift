import Darwin
import Foundation

public struct Catalog: Sendable {
    public let skills: [Skill]
    public let issues: [String]
}

public struct PackageContents: Sendable {
    public let files: [SkillFile]
    public let truncated: Bool
}

public actor Library {
    private let discovery: Discovery
    private let historyFile: URL

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        stateDirectory: URL = URL.applicationSupportDirectory.appending(path: "Skills Atlas"),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        discovery = Discovery(home: home, environment: environment)
        historyFile = stateDirectory.appending(path: "catalog.json")
    }

    public func scan(project: URL? = nil, includePluginCache: Bool = false) -> Catalog {
        var issues: [String] = []
        var history = History()
        var canSave = true
        do {
            history = try loadHistory()
        } catch {
            canSave = false
            issues.append("Couldn’t read Skills Atlas history. \(error.localizedDescription)")
        }
        var locations: [SkillLocation] = []
        var seenPaths = Set<String>()
        var historyChanged = false
        let now = Date()

        for root in discovery.roots(project: project, includePluginCache: includePluginCache) {
            if exists(root.url), !FileManager.default.isReadableFile(atPath: root.url.path) {
                issues.append("Can’t read \(root.url.path).")
                continue
            }
            for folder in skillFolders(in: root) {
                let file = folder.appending(path: "SKILL.md")
                let agents = discovery.agents(for: root, folder: folder)
                guard !agents.isEmpty, seenPaths.insert(file.path).inserted else { continue }
                do {
                    let manifest = try loadManifest(folder, file: file)
                    let id = Identity(folder.resolvingSymlinksInPath())
                    let previous = history.locations[file.path]
                    let installed = id == nil || id != previous?.identity ? nil : previous?.installation
                    let firstSeen = previous?.identity == id ? previous?.firstSeen ?? now : now
                    let seen = Seen(identity: id, firstSeen: firstSeen, installation: installed)
                    if seen != previous {
                        history.locations[file.path] = seen
                        historyChanged = true
                    }
                    let resolved = file.resolvingSymlinksInPath().standardizedFileURL
                    let modified = try? resolved.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                    let linked = resolved.path != file.standardizedFileURL.path
                    let invocation = root.claudeNamespace.map { "\($0):\(folder.lastPathComponent)" } ?? folder.lastPathComponent
                    locations.append(SkillLocation(
                        file: file, folder: folder, scope: root.scope, agents: agents,
                        manifest: manifest, origin: installed?.source ?? root.origin,
                        activityName: agents.contains(.claude) ? invocation : nil,
                        linked: linked, firstSeen: firstSeen, installedAt: installed?.date, folderCreatedAt: id?.created, modifiedAt: modified,
                        canRemove: installed != nil && !linked && canSave
                    ))
                } catch {
                    issues.append("\(file.path) · \(error.localizedDescription)")
                }
            }
        }

        // Preserve receipts outside the current project and avoid rewriting on idle rescans.
        if canSave && historyChanged {
            do { try saveHistory(history) }
            catch { issues.append("Couldn’t save Skills Atlas history. \(error.localizedDescription)") }
        }

        let skills = Dictionary(grouping: locations, by: { $0.manifest.name.lowercased() })
            .map { id, locations in Skill(id: id, locations: locations.sorted(by: locationOrder)) }
            .sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
        return Catalog(skills: skills, issues: issues)
    }

    public func inspect(folder: URL) throws -> SkillManifest {
        try loadManifest(folder, file: folder.appending(path: "SKILL.md"))
    }

    public func instructions(for file: URL) throws -> SkillInstructions {
        try SkillInstructions.read(Data(contentsOf: readableManifest(file)))
    }

    public func contents(folder: URL) -> PackageContents {
        let source = folder.resolvingSymlinksInPath().standardizedFileURL
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(atPath: source.path) else {
            return PackageContents(files: [], truncated: false)
        }

        var files: [SkillFile] = []
        for case let path as String in enumerator {
            if path.split(separator: "/").last?.hasPrefix(".") == true {
                enumerator.skipDescendants()
                continue
            }
            let url = source.appending(path: path)
            guard let type = (try? manager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
            else { continue }
            let isLink = type == .typeSymbolicLink
            if type == .typeDirectory { continue }
            if files.count == 500 {
                return PackageContents(files: files.sorted { $0.path < $1.path }, truncated: true)
            }
            files.append(SkillFile(path: path, url: url, isLink: isLink))
        }
        return PackageContents(files: files.sorted { $0.path < $1.path }, truncated: false)
    }

    public func destination(for name: String, agent: Agent, project: URL?) -> URL {
        discovery.installRoot(agent: agent, project: project).appending(path: name, directoryHint: .isDirectory)
    }

    public func install(folder: URL, agent: Agent, project: URL?) throws -> String {
        let source = folder.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try inspect(folder: source)
        let name = manifest.name
        guard manifest.warning == nil, name.count <= 64,
              name.wholeMatch(of: /[a-z0-9]+(-[a-z0-9]+)*/) != nil
        else { throw AtlasError("Use a valid skill name and description before installing this folder.") }
        if agent == .claude && ["synced", "anthropic-skills"].contains(name) {
            throw AtlasError("Claude Code reserves the name “\(name)”.")
        }

        let manager = FileManager.default
        let target = destination(for: name, agent: agent, project: project).standardizedFileURL
        let parent = target.deletingLastPathComponent()
        guard !exists(target) else { throw AtlasError("A folder already exists at \(target.path).") }
        guard !parent.resolvingSymlinksInPath().path.hasPrefix(source.path + "/"),
              parent.resolvingSymlinksInPath().path != source.path
        else { throw AtlasError("Choose a destination outside the source skill folder.") }
        if let project, !manager.fileExists(atPath: project.path) {
            throw AtlasError("The selected project folder is no longer available.")
        }

        var history = try loadHistory()
        try validatePackage(source)
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".atlas-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: staging) }
        try manager.copyItem(at: source, to: staging)
        try validatePackage(staging)

        guard let identity = Identity(staging) else {
            throw AtlasError("Couldn’t verify the identity of the new skill folder.")
        }
        let date = Date()
        let key = target.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        history.locations[key] = Seen(
            identity: identity, firstSeen: date, installation: Installation(date: date, source: folder.path)
        )
        try saveHistory(history)
        guard renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            let failure = errno
            history.locations[key] = previous
            try? saveHistory(history)
            if failure == EEXIST { throw AtlasError("A folder already exists at \(target.path).") }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return name
    }

    public func moveToTrash(_ location: SkillLocation) throws {
        var history = try loadHistory()
        let folder = location.folder.standardizedFileURL
        guard location.canRemove, folder.resolvingSymlinksInPath().path == folder.path,
              let previous = history.locations[location.id], previous.installation != nil,
              let identity = Identity(folder), previous.identity == identity
        else { throw AtlasError("This folder no longer matches the copy installed by Skills Atlas.") }
        try FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        history.locations[location.id] = nil
        try? saveHistory(history)
    }

    public func readActivity(source: Agent) throws -> ActivityReport {
        switch source {
        case .claude:
            try ActivityReader.scan(root: discovery.claudeHome.appending(path: "projects"), source: source)
        case .gemini:
            try ActivityReader.scan(root: discovery.geminiHome.appending(path: "tmp"), source: source)
        default:
            throw AtlasError("Activity is unavailable for \(source.name).")
        }
    }

    private func loadManifest(_ folder: URL, file: URL) throws -> SkillManifest {
        try SkillManifest.read(readableManifest(file), fallback: folder.lastPathComponent)
    }

    private func readableManifest(_ file: URL) throws -> URL {
        let resolved = file.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= 2_000_000
        else { throw AtlasError("SKILL.md must be a regular text file under 2 MB.") }
        return resolved
    }

    private func skillFolders(in root: SkillRoot) -> [URL] {
        var found: [URL] = []

        func visit(_ folder: URL, depth: Int, ancestors: Set<String>) {
            let resolved = folder.resolvingSymlinksInPath().path
            guard !ancestors.contains(resolved) else { return }
            if exists(folder.appending(path: "SKILL.md")) {
                found.append(folder)
                if depth > 0 { return }
            }
            guard depth < root.depth else { return }
            let next = ancestors.union([resolved])
            for child in children(folder) {
                if depth == 0 && root.excludedFolders.contains(child.lastPathComponent.lowercased()) { continue }
                guard (try? child.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                else { continue }
                visit(child, depth: depth + 1, ancestors: next)
            }
        }

        visit(root.url, depth: 0, ancestors: [])
        return found
    }

    private func validatePackage(_ folder: URL) throws {
        var traversalError: Error?
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil, errorHandler: { _, error in
                traversalError = error
                return false
            }
        ) else { throw AtlasError("Couldn’t read the skill folder.") }
        for case let url as URL in entries {
            let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard type == .typeRegular || type == .typeDirectory else {
                throw AtlasError("The package contains a link or special file (\(url.lastPathComponent)). Copy its contents into the skill folder before installing.")
            }
        }
        if let traversalError { throw traversalError }
    }

    private func locationOrder(_ first: SkillLocation, _ second: SkillLocation) -> Bool {
        let order: [SkillScope] = [.personal, .project, .account, .plugin, .builtIn, .cache]
        let left = order.firstIndex(of: first.scope) ?? order.count
        let right = order.firstIndex(of: second.scope) ?? order.count
        return left == right ? first.id < second.id : left < right
    }

    private func loadHistory() throws -> History {
        guard exists(historyFile) else { return History() }
        return try JSONDecoder().decode(History.self, from: Data(contentsOf: historyFile))
    }

    private func saveHistory(_ history: History) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(history)
        guard (try? Data(contentsOf: historyFile)) != data else { return }
        try FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: historyFile, options: .atomic)
    }

    private struct History: Codable {
        var locations: [String: Seen] = [:]
    }

    private struct Seen: Codable, Equatable {
        let identity: Identity?
        let firstSeen: Date
        let installation: Installation?
    }

    private struct Installation: Codable, Equatable {
        let date: Date
        let source: String
    }

    private struct Identity: Codable, Equatable {
        let volume: UInt64
        let inode: UInt64
        let created: Date?

        init?(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let volume = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber
            else { return nil }
            self.volume = volume.uint64Value
            self.inode = inode.uint64Value
            created = attributes[.creationDate] as? Date
        }
    }
}
