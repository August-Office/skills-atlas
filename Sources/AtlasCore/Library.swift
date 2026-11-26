import CryptoKit
import Darwin
import Foundation

public struct Catalog: Equatable, Sendable {
    public let skills: [Skill]
    public let issues: [ScanIssue]
}

public struct ICloudSyncReport: Equatable, Sendable {
    public let count: Int
    public let downloading: Int
    public let issues: [String]
    public let libraryChanged: Bool
    public let removedCopies: [ICloudSkillCopy]
}

/// What sharing every personal skill did: how many new copies went to iCloud, and which couldn't, with why.
public struct ICloudShareSummary: Sendable {
    public let added: Int
    public let skipped: [String]
}

public struct ICloudSkillCopy: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let agent: Agent
}

public struct AgentStatus: Identifiable, Equatable, Sendable {
    public var id: String { definition.id }
    public let definition: AgentDefinition
    /// A config folder, app or command for this agent exists.
    public let isDetected: Bool
    /// At least one of the agent's personal skills folders exists.
    public let hasSkillFolder: Bool
    public let personalInstall: URL
    public let state: AgentState
}

public struct InstallTarget: Hashable, Sendable {
    /// Pass this agent to `install` and `destination(for:agent:project:)`.
    public let agent: Agent
    /// The skills folder the copy goes into.
    public let folder: URL
    /// Requested agents this copy makes the skill available to.
    public let serves: [Agent]
    /// Agents that weren't requested but read this folder too.
    public let alsoReadBy: [Agent]
}

public struct SkillRemovalFailure: Identifiable, Sendable {
    public var id: String { location.id }
    public let location: SkillLocation
    public let message: String

    public init(location: SkillLocation, message: String) {
        self.location = location
        self.message = message
    }
}

public actor Library {
    let discovery: Discovery
    let stateDirectory: URL
    private let historyFile: URL
    private var scannedManifests: [String: SkillManifest] = [:]
    private let fingerprints = FingerprintCache()
    /// The last iCloud sync that finished cleanly, with what its folders looked like afterwards.
    /// While they look the same, the next sync has nothing to do; see `syncICloud(folder:)`.
    private var lastICloudSync: (signature: String, report: ICloudSyncReport)?
    /// Health analyses by package, reused across runs. Per library, so one library's pruning never evicts another's.
    nonisolated let healthCache = HealthCache()
    /// The app may ask macOS for a notarization ticket. CLI runs use local validation only.
    let allowNotarizationLookup: Bool
    /// Health fix trials by package folder; see Health/HealthFixes.swift.
    nonisolated let healthFixCache = HealthFixCache()
    /// Activity counts; see Activity/ActivityIndex.swift.
    let activityIndex: ActivityIndex

    public init(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        stateDirectory: URL = URL.applicationSupportDirectory.appending(path: "Skills Atlas"),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        registry: AgentRegistry = .shared,
        applications: ApplicationLookup = .system,
        allowNotarizationLookup: Bool = false
    ) {
        discovery = Discovery(home: home, environment: environment, registry: registry, applications: applications)
        self.stateDirectory = stateDirectory
        self.allowNotarizationLookup = allowNotarizationLookup
        historyFile = stateDirectory.appending(path: "catalog.json")
        activityIndex = ActivityIndex(file: stateDirectory.appending(path: "activity.json"))
    }

    public func scan(project: URL? = nil, includePluginCache: Bool = false, iCloudEnabled: Bool = false) -> Catalog {
        scan(project: project, includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled) { _ in true }
    }

    /// Scans only the roots `including` accepts. Callers that scan many project scopes use it to
    /// skip the personal roots they already have, which otherwise made each scope a full rescan.
    func scan(project: URL?, includePluginCache: Bool = false, iCloudEnabled: Bool = false,
              including: (SkillRoot) -> Bool) -> Catalog {
        var issues: [ScanIssue] = []
        var history = History()
        var canSave = true
        do {
            history = try loadHistory()
        } catch {
            canSave = false
            issues.append(ScanIssue(.history, path: historyFile.path,
                                    "Atlas can’t read its install history, so removal is turned off until it can. \(error.localizedDescription)"))
        }
        var nextManifests: [String: SkillManifest] = [:]
        var locations: [SkillLocation] = []
        var seenPaths = Set<String>()
        var locationIndices: [String: Int] = [:]
        var walked: [String: Result<PackageInventory, any Error>] = [:]
        var historyChanged = false
        let now = AtlasClock.now
        let cloudPaths = Set((history.iCloud ?? [:]).values.filter { $0.removedLocally != true }.map(\.path))
        let directoryOrigins = discovery.directoryOrigins(project: project)

        let localScopes: Set<SkillScope> = [.personal, .project]
        let roots = discovery.roots(project: project, includePluginCache: includePluginCache)
        let skipsRoots = roots.contains { !including($0) }
        // When a custom folder also exposes a managed copy, keep its managed scope and protections.
        let orderedRoots = roots.filter { !localScopes.contains($0.scope) } + roots.filter { localScopes.contains($0.scope) }
        for root in orderedRoots where including(root) {
            if exists(root.url), !FileManager.default.isReadableFile(atPath: root.url.path) {
                issues.append(ScanIssue(.unreadableFolder, path: root.url.path,
                                        "Atlas doesn’t have permission to read this folder. Check its permissions in Finder."))
                continue
            }
            for folder in skillFolders(in: root, issues: &issues) {
                let file = folder.appending(path: "SKILL.md")
                let agents = discovery.agents(for: root, folder: folder)
                guard !agents.isEmpty else { continue }
                guard seenPaths.insert(file.path).inserted else {
                    if let index = locationIndices[file.path],
                       localScopes.contains(root.scope), root.scope == locations[index].scope {
                        locations[index].agents = Set(locations[index].agents).union(agents).sorted()
                    }
                    continue
                }
                do {
                    let readable = try readableManifest(file)
                    let data = try Data(contentsOf: readable)
                    let cached = scannedManifests[file.path]
                    let manifest: SkillManifest
                    if let cached, cached.digest == SHA256.hash(data: data) {
                        manifest = cached
                    } else {
                        manifest = try SkillManifest.read(data, fallback: folder.lastPathComponent)
                    }
                    nextManifests[file.path] = manifest
                    let id = FileIdentity(folder.resolvingSymlinksInPath())
                    let previous = history.locations[file.path]
                    let installed = id == nil || id != previous?.identity ? nil : previous?.installation
                    let firstSeen = previous?.identity == id ? previous?.firstSeen ?? now : now
                    let seen = Seen(identity: id, firstSeen: firstSeen, installation: installed)
                    if seen != previous {
                        history.locations[file.path] = seen
                        historyChanged = true
                    }
                    let resolved = readable.standardizedFileURL
                    let directoryOrigin = directoryOrigins[resolved.deletingLastPathComponent().path]
                    let modified = try? resolved.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?.plausibleFileDate
                    let linked = resolved.path != file.standardizedFileURL.path
                    let isICloudCopy = root.scope == .personal && cloudPaths.contains(folder.path)
                    let removal = if canSave, localScopes.contains(root.scope), folder.path != root.url.path {
                        removableItem(at: folder)
                    } else {
                        nil as SkillRemoval?
                    }
                    let inventory: PackageInventory?
                    // Links make several locations share one real folder; walk it once per scan.
                    let physical = folder.resolvingSymlinksInPath().standardizedFileURL.path
                    let outcome = walked[physical] ?? Result { try PackageScanner.inventory(of: folder, cache: fingerprints) }
                    walked[physical] = outcome
                    switch outcome {
                    case .success(let found):
                        inventory = found
                        if let limit = found.limitMessage {
                            issues.append(ScanIssue(.oversizedPackage, path: folder.path, limit + " Atlas can’t tell whether copies match."))
                        }
                    case .failure(let error):
                        inventory = nil
                        issues.append(ScanIssue(.unreadableFolder, path: folder.path, error.localizedDescription))
                    }
                    let origin = installed?.source ?? directoryOrigin ?? root.origin
                    var availability: SkillAvailability = switch root.scope {
                    case .cache: root.availability ?? .cached
                    case .plugin: root.availability ?? .unknown
                    default: .available
                    }
                    if let switches = root.skillSwitches {
                        availability = switches.availability(availability, name: manifest.name, file: readable)
                    }
                    locationIndices[file.path] = locations.count
                    locations.append(SkillLocation(
                        file: file, folder: folder, resolvedFolder: resolved.deletingLastPathComponent(),
                        scope: root.scope, agents: agents, manifest: manifest, origin: origin,
                        provenance: Provenance.key(origin: origin, scope: root.scope),
                        namespace: root.claudeNamespace,
                        linked: linked, firstSeen: firstSeen, installedAt: installed?.date, folderCreatedAt: id?.created?.plausibleFileDate, modifiedAt: modified,
                        isICloudManaged: iCloudEnabled && isICloudCopy,
                        isICloudCopy: isICloudCopy,
                        fingerprint: inventory?.fingerprint,
                        hasUncomparedContents: inventory?.hasUnrestorableContents ?? true,
                        installedFingerprint: installed?.fingerprint,
                        availability: availability,
                        removal: removal
                    ))
                } catch {
                    issues.append(ScanIssue(.invalidManifest, path: file.path, error.localizedDescription))
                }
            }
        }

        // Preserve receipts outside the current project and avoid rewriting on idle rescans.
        if canSave && historyChanged {
            do { try saveHistory(history) }
            catch { issues.append(ScanIssue(.history, path: historyFile.path, "Atlas couldn’t save its history. \(error.localizedDescription)")) }
        }

        // A partial scan keeps the cached manifests of the roots it skipped.
        scannedManifests = skipsRoots ? scannedManifests.merging(nextManifests) { $1 } : nextManifests
        return Catalog(skills: SkillGrouping.group(locations), issues: issues)
    }

    public func inspect(folder: URL) throws -> SkillManifest {
        try loadManifest(folder, file: folder.appending(path: "SKILL.md"))
    }

    public func instructions(for file: URL) throws -> SkillInstructions {
        try SkillInstructions.read(Data(contentsOf: readableManifest(file)))
    }

    /// Everything in a package, including hidden files, plus what Atlas leaves out.
    public func inventory(folder: URL) throws -> PackageInventory {
        try PackageScanner.inventory(of: folder, cache: fingerprints)
    }

    /// The fewest install folders that make a skill available to `agents`. Each target names the
    /// agent whose folder it is, the requested agents it serves, and any other agents that read the
    /// same folder, so the person can see the side effect before installing.
    public func installTargets(for agents: Set<Agent>, project: URL?) -> [InstallTarget] {
        let candidates = Agent.allCases.filter(agents.contains).map { agent in
            (agent: agent, readers: Set(discovery.readers(ofInstallRootFor: agent, project: project)))
        }
        var remaining = agents
        var targets: [InstallTarget] = []
        while !remaining.isEmpty {
            // Most requested agents covered first, then fewest unrequested readers.
            guard let best = candidates.filter({ remaining.contains($0.agent) }).max(by: { lhs, rhs in
                let left = (lhs.readers.intersection(remaining).count, -lhs.readers.subtracting(agents).count)
                let right = (rhs.readers.intersection(remaining).count, -rhs.readers.subtracting(agents).count)
                return left < right
            }) else { break }
            let served = best.readers.intersection(remaining)
            remaining.subtract(served)
            targets.append(InstallTarget(
                agent: best.agent,
                folder: discovery.installRoot(agent: best.agent, project: project),
                serves: Agent.allCases.filter(served.contains),
                alsoReadBy: Agent.allCases.filter(best.readers.subtracting(agents).contains)
            ))
        }
        return targets
    }

    public func destination(for name: String, agent: Agent, project: URL?) -> URL {
        discovery.installRoot(agent: agent, project: project).appending(path: name, directoryHint: .isDirectory)
    }

    /// Copies a reviewed folder. Pass the fingerprint from the inventory the person reviewed: if the
    /// folder changed since, Atlas refuses rather than install something they didn't see.
    public func install(folder: URL, agent: Agent, project: URL?, reviewedFingerprint: String? = nil) throws -> String {
        let source = folder.resolvingSymlinksInPath().standardizedFileURL
        let manifest = try inspect(folder: source)
        return try install(manifest: manifest, agent: agent, project: project, origin: folder.path, source: source,
                           reviewedFingerprint: reviewedFingerprint) { staging in
            try FileManager.default.copyItem(at: source, to: staging)
            try PackageScanner.removeExcludedEntries(in: staging)
        }
    }

    public func install(_ package: DirectoryPackage, agent: Agent, project: URL?) throws -> String {
        try install(manifest: package.manifest, agent: agent, project: project, origin: package.page.absoluteString) { staging in
            try package.write(to: staging)
        }
    }

    func install(
        manifest: SkillManifest, agent: Agent, project: URL?, origin: String, source: URL? = nil,
        reviewedFingerprint: String? = nil, provenance: ProvenanceRecord? = nil, stage: (URL) throws -> Void
    ) throws -> String {
        let name = manifest.name
        guard manifest.warning == nil, isInstallableSkillName(name)
        else { throw AtlasError("Check the name and description in SKILL.md. Use up to 64 lowercase letters, numbers, and hyphens for the name.") }
        try checkNameNotReserved(name, for: agent)

        let manager = FileManager.default
        let target = destination(for: name, agent: agent, project: project).standardizedFileURL
        let parent = target.deletingLastPathComponent()
        guard !exists(target) else { throw AtlasError("A folder already exists at \(target.path). Choose another agent or project.") }
        if let source {
            let resolved = parent.resolvingSymlinksInPath().path
            guard resolved != source.path, !resolved.hasPrefix(source.path + "/") else {
                throw AtlasError("Choose a destination outside the source skill folder.")
            }
        }
        if let project, !manager.fileExists(atPath: project.path) {
            throw AtlasError("Atlas can’t find this project folder. Choose the project again.")
        }

        var history = try loadHistory()
        var installOrigin = origin
        if let source, let identity = FileIdentity(source),
           let receipt = history.locations[URL(fileURLWithPath: origin).standardizedFileURL.appending(path: "SKILL.md").path],
           receipt.identity == identity, let original = receipt.installation?.source,
           let url = URL(string: original), let page = DirectorySkill(page: url)?.page {
            installOrigin = page.absoluteString
        }
        if let source { try validatePackage(source) }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".atlas-import-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: staging) }
        try stage(staging)
        try validatePackage(staging)
        try PackageScanner.normalizePermissions(in: staging)
        let staged = try PackageScanner.inventory(of: staging)
        if let limit = staged.limitMessage { throw AtlasError(limit + " Atlas installs packages within these limits only.") }
        if let reviewedFingerprint, staged.fingerprint != reviewedFingerprint {
            throw AtlasError("The skill folder changed after you reviewed it. Review it again before installing.")
        }

        guard let identity = FileIdentity(staging) else {
            throw AtlasError("Couldn’t verify the identity of the new skill folder.")
        }
        let date = Date()
        let key = target.appending(path: "SKILL.md").path
        let previous = history.locations[key]
        history.locations[key] = Seen(
            identity: identity, firstSeen: date,
            installation: Installation(date: date, source: installOrigin, fingerprint: staged.fingerprint, provenance: provenance)
        )
        try saveHistory(history)
        guard renamex_np(staging.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            let failure = errno
            history.locations[key] = previous
            try? saveHistory(history)
            if failure == EEXIST { throw AtlasError("A folder already exists at \(target.path). Choose another agent or project.") }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return name
    }

    @discardableResult
    public func moveToTrash(_ location: SkillLocation) throws -> URL? {
        var history = try loadHistory()
        let folder = location.folder.standardizedFileURL
        guard let expected = location.removal, removableItem(at: folder) == expected else {
            throw AtlasError("This copy changed on disk. Refresh the library and try again.")
        }
        if expected.kind == .folder {
            guard (try? inspect(folder: folder).digest) == location.manifest.digest else {
                throw AtlasError("SKILL.md changed on disk. Refresh the library and try again.")
            }
        }

        let previousICloud = history.iCloud
        if let key = previousICloud?.first(where: { $0.value.path == folder.path && $0.value.removedLocally != true })?.key {
            history.iCloud?[key]?.removedLocally = true
            try saveHistory(history)
        }
        var trashURL: NSURL?
        do {
            // A directory URL can carry a trailing slash, which would follow a directory symlink.
            let item = URL(fileURLWithPath: folder.path, isDirectory: false)
            try FileManager.default.trashItem(at: item, resultingItemURL: &trashURL)
        } catch {
            history.iCloud = previousICloud
            try? saveHistory(history)
            throw error
        }
        history.locations.removeValue(forKey: location.id)
        try? saveHistory(history)
        return trashURL as URL?
    }

    public func moveToTrash(_ locations: [SkillLocation]) -> [SkillRemovalFailure] {
        // Move links first so a selected folder and its links can be removed together.
        let ordered = locations.filter { $0.removalKind == .link } + locations.filter { $0.removalKind != .link }
        return ordered.compactMap { location in
            do {
                try moveToTrash(location)
                return nil
            } catch {
                return SkillRemovalFailure(location: location, message: error.localizedDescription)
            }
        }
    }

    func removableItem(at folder: URL) -> SkillRemoval? {
        let parent = folder.deletingLastPathComponent().standardizedFileURL
        guard parent.path == parent.resolvingSymlinksInPath().path,
              let identity = FileIdentity(folder),
              let mode = fileMode(folder)
        else { return nil }
        switch mode & S_IFMT {
        case S_IFDIR: return SkillRemoval(kind: .folder, identity: identity)
        case S_IFLNK: return SkillRemoval(kind: .link, identity: identity)
        default: return nil
        }
    }

    /// Every known agent with whether it looks installed on this Mac.
    public func agentStatuses() -> [AgentStatus] {
        discovery.registry.all.map { definition in
            let roots = definition.globalRoots.map { discovery.resolve($0.location) }
            let detected = discovery.isDetected(definition)
            let install = discovery.installRoot(agent: definition.agent, project: nil)
            return AgentStatus(
                definition: definition,
                isDetected: detected,
                hasSkillFolder: roots.contains { exists($0) },
                personalInstall: install,
                state: discovery.state(of: definition, detected: detected, hasSkillFolder: exists(install))
            )
        }
    }

    func loadManifest(_ folder: URL, file: URL) throws -> SkillManifest {
        try SkillManifest.read(readableManifest(file), fallback: folder.lastPathComponent)
    }

    func readableManifest(_ file: URL) throws -> URL {
        let resolved = file.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(resolved.path, &info) == 0 else {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil {
                throw AtlasError("SKILL.md is a link to a file that no longer exists.")
            }
            if !FileManager.default.isReadableFile(atPath: file.deletingLastPathComponent().path) {
                throw AtlasError("Atlas doesn’t have permission to read this folder.")
            }
            throw AtlasError("SKILL.md is missing.")
        }
        if info.st_mode & S_IFMT == S_IFLNK {
            // resolvingSymlinksInPath leaves a dangling link unresolved.
            throw AtlasError("SKILL.md is a link to a file that no longer exists.")
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= 2_000_000
        else { throw AtlasError("SKILL.md must be a regular text file under 2 MB.") }
        return resolved
    }

    func skillFolders(in root: SkillRoot) -> [URL] {
        var ignored: [ScanIssue] = []
        return skillFolders(in: root, issues: &ignored)
    }

    /// Folders one root may walk. Roots are up to 8 levels deep and links are followed, so a link to
    /// a large tree (`~/.agents/skills/all -> ~`) would otherwise make every scan crawl it.
    static let maxFoldersPerRoot = 20_000

    func skillFolders(in root: SkillRoot, issues: inout [ScanIssue], maxFolders: Int = maxFoldersPerRoot) -> [URL] {
        var found: [URL] = []
        var broken: [ScanIssue] = []
        var budget = maxFolders

        func visit(_ folder: URL, depth: Int, ancestors: Set<String>) {
            let resolved = folder.resolvingSymlinksInPath().path
            guard !ancestors.contains(resolved), budget > 0 else { return }
            budget -= 1
            if budget == 0 {
                broken.append(ScanIssue(.tooManyFolders, path: root.url.path,
                                        "Atlas stopped after \(maxFolders.formatted()) folders, so some skills here may be missing. Check for links to large folders, such as your home folder."))
            }
            // Without search permission SKILL.md can't even be seen, so the skill would vanish silently.
            if depth > 0, access(folder.path, R_OK | X_OK) != 0 {
                broken.append(ScanIssue(.unreadableFolder, path: folder.path,
                                        "Atlas doesn’t have permission to read this folder, so any skill in it is missing from the library. Check its permissions in Finder."))
                return
            }
            if exists(folder.appending(path: "SKILL.md")) {
                found.append(folder)
                if depth > 0 { return }
            }
            guard depth < root.depth else { return }
            let next = ancestors.union([resolved])
            for child in children(folder) {
                if depth == 0 && root.excludedFolders.contains(child.lastPathComponent.lowercased()) { continue }
                guard isFolder(child.resolvingSymlinksInPath()) else {
                    if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: child.path),
                       !FileManager.default.fileExists(atPath: child.resolvingSymlinksInPath().path) {
                        broken.append(ScanIssue(.brokenLink, path: child.path,
                                                "This link points to \(abbreviate(target)), which no longer exists. Remove the link or restore its target."))
                    }
                    continue
                }
                visit(child, depth: depth + 1, ancestors: next)
            }
        }

        visit(root.url, depth: 0, ancestors: [])
        issues += broken
        return found
    }

    func validatePackage(_ folder: URL) throws {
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
                throw AtlasError("Replace \(url.lastPathComponent) with a regular file or folder before installing.")
            }
        }
        if let traversalError { throw traversalError }
    }

    func loadHistory() throws -> History {
        guard exists(historyFile) else { return History() }
        return try JSONDecoder().decode(History.self, from: Data(contentsOf: historyFile))
    }

    func saveHistory(_ history: History) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(history)
        guard (try? Data(contentsOf: historyFile)) != data else { return }
        try FileManager.default.createDirectory(at: historyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: historyFile, options: .atomic)
    }

    struct History: Codable {
        var locations: [String: Seen] = [:]
        var iCloud: [String: CloudReceipt]?
        /// iCloud keys the person stopped syncing, here or on another Mac. Sharing everything skips
        /// them, so Stop Syncing isn't undone by the next pass. Add to iCloud clears the entry.
        var iCloudStopped: Set<String>?
    }

    struct CloudReceipt: Codable, Equatable {
        let path: String
        let digest: String
        var removedLocally: Bool?
    }

    public struct Seen: Codable, Equatable, Sendable {
        public let identity: FileIdentity?
        public let firstSeen: Date
        public let installation: Installation?
    }

    public struct Installation: Codable, Equatable, Sendable {
        let date: Date
        let source: String
        /// Package fingerprint at install time. Older receipts don't have one.
        var fingerprint: String?
        /// Where the package came from in detail. Older receipts don't have one.
        var provenance: ProvenanceRecord?
        /// When Atlas last replaced the package through an update or rollback.
        var updated: Date?
        /// Set when the current package was restored from a backup: the backup's ID.
        var restoredFrom: String?
        /// Preserved when Atlas changes a package it has already recorded.
        var installer: RecordedSkillInstaller?
    }

}

extension Library {
    public func prepareICloudFolder(_ folder: URL) throws {
        let manager = FileManager.default
        let drive = folder.deletingLastPathComponent()
        guard isFolder(drive) else {
            throw AtlasError("Turn on iCloud Drive in System Settings, then try again.")
        }
        if !exists(folder) {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        _ = try CloudSkillStore(folder: folder).keys()
    }

    public func addToICloud(_ location: SkillLocation, agent: Agent, folder: URL) throws {
        guard location.scope == .personal, location.agents.contains(agent), !location.linked,
              isInstallableSkillName(location.manifest.name)
        else { throw AtlasError("Choose a personal skill folder with a valid name to sync.") }
        let key = CloudSkillKey(agent: agent, name: location.manifest.name)
        let store = CloudSkillStore(folder: folder)
        let local = try CloudSkill(folder: location.folder)
        _ = try local.manifest(for: key)
        var history = try loadHistory()
        if let other = history.iCloud?.first(where: { $0.key != key.filename && $0.value.path == location.folder.path }),
           let existingKey = CloudSkillKey(filename: other.key) {
            throw AtlasError("This location already syncs for \(existingKey.agent.name).")
        }
        if try store.keys().contains(key) {
            guard let remote = try store.read(key) else {
                throw AtlasError("The existing iCloud copy is still downloading. Try again shortly.")
            }
            guard local.digest == remote.digest else {
                throw AtlasError("iCloud already has a different copy for \(agent.name). To replace it, choose Stop Syncing on a Mac with that copy.")
            }
        } else {
            try store.write(local, for: key, replacing: nil)
        }
        recordICloud(key, path: location.folder.path, digest: local.digest, in: &history)
        history.iCloudStopped?.remove(key.filename)
        try saveHistory(history)
    }

    /// Shares every personal skill on this Mac that isn't in iCloud yet, so other Macs install it on
    /// their next sync. Each folder syncs once, under the agent whose default folder it is. Linked
    /// folders are skipped (their real folder syncs instead), as are copies iCloud can't take; the
    /// summary says why.
    public func addAllToICloud(_ skills: [Skill], folder: URL) throws -> ICloudShareSummary {
        let history = try loadHistory()
        var receipts = history.iCloud ?? [:]
        let stopped = history.iCloudStopped ?? []
        func standardizedPaths(_ receipts: [String: CloudReceipt]) -> Set<String> {
            Set(receipts.values.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        }
        var receiptPaths = standardizedPaths(receipts)
        let inCloud = Set(try CloudSkillStore(folder: folder).keys().map(\.filename))
        var added = 0
        var skipped: [String] = []
        for skill in skills {
            for location in skill.locations where location.scope == .personal && !location.linked {
                let name = location.manifest.name
                let path = location.folder.standardizedFileURL.path
                guard !receiptPaths.contains(path) else { continue }
                // Names agents can't install can't sync either. Health already reports them, so
                // repeating it here every pass would only add noise.
                guard isInstallableSkillName(name) else { continue }
                let home = location.agents.first {
                    destination(for: name, agent: $0, project: nil).standardizedFileURL.path == path
                }
                guard let agent = home ?? location.agents.first else { continue }
                let key = CloudSkillKey(agent: agent, name: name)
                guard !stopped.contains(key.filename) else { continue }
                if let other = receipts[key.filename], URL(fileURLWithPath: other.path).standardizedFileURL.path != path {
                    skipped.append("\(name): another copy for \(agent.name) already syncs, at \(other.path).")
                    continue
                }
                do {
                    try addToICloud(location, agent: agent, folder: folder)
                    receipts = try loadHistory().iCloud ?? [:]
                    receiptPaths = standardizedPaths(receipts)
                    added += 1
                } catch {
                    // When iCloud already holds this key, sync reports any conflict itself.
                    if !inCloud.contains(key.filename) { skipped.append("\(name): \(error.localizedDescription)") }
                }
            }
        }
        var seen = Set<String>()
        return ICloudShareSummary(added: added, skipped: skipped.filter { seen.insert($0).inserted })
    }

    public func stopSyncing(_ location: SkillLocation, folder: URL) throws {
        var history = try loadHistory()
        guard location.isICloudManaged,
              let filename = history.iCloud?.first(where: { $0.value.path == location.folder.path })?.key,
              let key = CloudSkillKey(filename: filename)
        else { throw AtlasError("This location is no longer syncing.") }
        try CloudSkillStore(folder: folder).remove(key)
        history.iCloud?.removeValue(forKey: filename)
        history.iCloudStopped = (history.iCloudStopped ?? []).union([filename])
        try saveHistory(history)
    }

    public func syncICloud(folder: URL) throws -> ICloudSyncReport {
        let store = CloudSkillStore(folder: folder)
        let keys = try store.keys()
        var history = try loadHistory()
        // The app syncs every 30 seconds, and a full pass reads and hashes every synced skill on both
        // sides. When nothing in iCloud or in the synced local folders has changed since a clean pass,
        // the answer is the same, so return it without the reads.
        if let last = lastICloudSync, last.signature == iCloudSignature(folder: folder, history: history) {
            return ICloudSyncReport(
                count: last.report.count, downloading: 0, issues: [], libraryChanged: false,
                removedCopies: last.report.removedCopies
            )
        }
        lastICloudSync = nil
        let previous = history.iCloud ?? [:]
        let previousLocations = history.locations
        let previousStopped = history.iCloudStopped
        var issues: [String] = []
        var downloading = 0
        var removedCopies: [ICloudSkillCopy] = []
        for key in keys {
            if previous[key.filename]?.removedLocally == true {
                removedCopies.append(ICloudSkillCopy(id: key.filename, name: key.name, agent: key.agent))
                continue
            }
            do {
                guard let remote = try store.read(key) else {
                    downloading += 1
                    continue
                }
                _ = try remote.manifest(for: key)
                try sync(remote, key: key, store: store, history: &history)
            } catch {
                issues.append("\(key.name) · \(key.agent.name): \(error.localizedDescription)")
            }
        }
        let activeKeys = Set(keys.map(\.filename))
        let departed = (history.iCloud ?? [:]).filter { !activeKeys.contains($0.key) && $0.value.removedLocally != true }.keys
        if !departed.isEmpty { history.iCloudStopped = (history.iCloudStopped ?? []).union(departed) }
        if let stopped = history.iCloudStopped, !stopped.isDisjoint(with: activeKeys) {
            history.iCloudStopped = stopped.subtracting(activeKeys)
        }
        history.iCloud = history.iCloud?.filter { activeKeys.contains($0.key) || $0.value.removedLocally == true }
        let changed = (history.iCloud ?? [:]) != previous || history.locations != previousLocations
            || history.iCloudStopped != previousStopped
        if changed { try saveHistory(history) }
        let report = ICloudSyncReport(
            count: keys.count, downloading: downloading, issues: issues,
            libraryChanged: changed, removedCopies: removedCopies
        )
        // Only a clean pass is remembered: downloads and problems may resolve without any file changing.
        if issues.isEmpty, downloading == 0, let signature = iCloudSignature(folder: folder, history: history) {
            lastICloudSync = (signature, report)
        }
        return report
    }

    /// What the iCloud folder and every synced local folder look like right now: names, sizes,
    /// modification and change times, and the sync receipts. Nil when it can't be worked out cheaply.
    func iCloudSignature(folder: URL, history: History) -> String? {
        var lines: [String] = []
        func describe(_ path: String) -> String {
            var info = stat()
            guard lstat(path, &info) == 0 else { return "missing" }
            return "\(info.st_mode)|\(info.st_size)|\(info.st_ino)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)|\(info.st_ctimespec.tv_sec).\(info.st_ctimespec.tv_nsec)"
        }
        func walk(_ root: String) -> Bool {
            lines.append("\(root)|\(describe(root))")
            var stack = [root]
            while let directory = stack.popLast() {
                guard let names = try? directoryNames(atPath: directory) else { continue }
                for name in names.sorted() where name != ".DS_Store" {
                    let path = directory + "/" + name
                    lines.append("\(path)|\(describe(path))")
                    if lines.count > 20_000 { return false }
                    var info = stat()
                    if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { stack.append(path) }
                }
            }
            return true
        }
        guard walk(folder.standardizedFileURL.path) else { return nil }
        for (key, receipt) in (history.iCloud ?? [:]).sorted(by: { $0.key < $1.key }) {
            lines.append("receipt|\(key)|\(receipt.path)|\(receipt.digest)|\(receipt.removedLocally == true)")
            if receipt.removedLocally != true, !walk(receipt.path) { return nil }
        }
        lines.append("stopped|\((history.iCloudStopped ?? []).sorted().joined(separator: ","))")
        return lines.joined(separator: "\n")
    }

    public func restoreICloudCopy(_ copy: ICloudSkillCopy, folder: URL) throws {
        var history = try loadHistory()
        guard history.iCloud?[copy.id]?.removedLocally == true,
              try CloudSkillStore(folder: folder).keys().contains(where: { $0.filename == copy.id })
        else { throw AtlasError("This skill is no longer available in iCloud Drive.") }
        history.iCloud?[copy.id]?.removedLocally = nil
        try saveHistory(history)
    }

    private func sync(_ remote: CloudSkill, key: CloudSkillKey, store: CloudSkillStore, history: inout History) throws {
        let receipt = history.iCloud?[key.filename]
        let target: URL
        if let receipt {
            target = URL(fileURLWithPath: receipt.path, isDirectory: true)
        } else {
            let candidates = personalCopies(of: key)
            guard candidates.count <= 1 else {
                throw AtlasError("Several personal copies share this name. Open the location menu for the copy you want to sync.")
            }
            target = candidates.first ?? destination(for: key.name, agent: key.agent, project: nil).standardizedFileURL
        }
        guard target.standardizedFileURL.path == target.resolvingSymlinksInPath().path else {
            throw AtlasError("The local skill path points to a link. \(target.path)")
        }
        if let other = history.iCloud?.first(where: { $0.key != key.filename && $0.value.path == target.path }),
           let otherKey = CloudSkillKey(filename: other.key) {
            throw AtlasError("This location already syncs for \(otherKey.agent.name).")
        }

        let digest: String
        if !exists(target) {
            try apply(remote, to: target, replacing: nil, history: &history)
            digest = remote.digest
        } else {
            let local = try CloudSkill(folder: target)
            if local.digest == remote.digest {
                digest = remote.digest
            } else if local.digest == receipt?.digest {
                try apply(remote, to: target, replacing: local.digest, history: &history)
                digest = remote.digest
            } else if remote.digest == receipt?.digest {
                _ = try local.manifest(for: key)
                try store.write(local, for: key, replacing: remote.digest)
                digest = local.digest
            } else {
                throw AtlasError("These copies differ. Atlas kept both. The local copy is at \(target.path).")
            }
        }
        recordICloud(key, path: target.path, digest: digest, in: &history)
    }

    private func personalCopies(of key: CloudSkillKey) -> [URL] {
        let roots = discovery.roots(project: nil, includePluginCache: false)
        var matches: [String: URL] = [:]
        for root in roots where root.scope == .personal && root.agents.contains(key.agent) {
            for folder in skillFolders(in: root) where discovery.agents(for: root, folder: folder).contains(key.agent) {
                let manifest = try? inspect(folder: folder)
                if manifest?.name.lowercased() == key.name || folder.lastPathComponent.lowercased() == key.name {
                    let resolved = folder.resolvingSymlinksInPath().path
                    if matches[resolved] == nil || resolved == folder.path {
                        matches[resolved] = folder.standardizedFileURL
                    }
                }
            }
        }
        return matches.values.sorted { $0.path < $1.path }
    }

    private func recordICloud(_ key: CloudSkillKey, path: String, digest: String, in history: inout History) {
        var receipts = history.iCloud ?? [:]
        receipts[key.filename] = CloudReceipt(path: path, digest: digest)
        history.iCloud = receipts
    }

    private func apply(_ package: CloudSkill, to target: URL, replacing digest: String?, history: inout History) throws {
        let manager = FileManager.default
        let parent = target.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: ".atlas-sync-\(UUID().uuidString)", directoryHint: .isDirectory)
        var cleanUp = true
        defer { if cleanUp { try? manager.removeItem(at: staging) } }
        try package.write(to: staging)
        let flags = digest == nil ? RENAME_EXCL : RENAME_SWAP
        let oldIdentity = FileIdentity(target)
        if let digest, try CloudSkill(folder: target).digest != digest {
            throw AtlasError("The local skill changed during sync. Try again.")
        }
        guard renamex_np(staging.path, target.path, UInt32(flags)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let digest, (try? CloudSkill(folder: staging).digest) != digest {
            if renamex_np(staging.path, target.path, UInt32(RENAME_SWAP)) != 0 {
                cleanUp = false
                throw AtlasError("The local skill changed during sync. The previous folder is at \(staging.path).")
            }
            throw AtlasError("The local skill changed during sync. Try again.")
        }
        let file = target.appending(path: "SKILL.md").path
        let previous = history.locations[file]
        let now = AtlasClock.now
        let installation = digest == nil
            ? Installation(date: now, source: "iCloud Drive", fingerprint: try? PackageScanner.inventory(of: target).fingerprint)
            : (oldIdentity == previous?.identity ? previous?.installation : nil)
        history.locations[file] = Seen(
            identity: FileIdentity(target), firstSeen: previous?.firstSeen ?? now, installation: installation
        )
        syncLinkedReceipts(to: target, replacing: oldIdentity, identity: FileIdentity(target), installation: installation, history: &history)
    }
}
