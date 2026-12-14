import CryptoKit
import Darwin
import Foundation

public struct Catalog: Equatable, Sendable {
    public let skills: [Skill]
    public let issues: [ScanIssue]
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
    private let allowPackageRecovery: Bool
    private var scannedManifests: [String: SkillManifest] = [:]
    private let fingerprints = FingerprintCache()
    /// The last iCloud sync that finished cleanly, with what its folders looked like afterwards.
    /// While they look the same, the next sync has nothing to do; see `syncICloud(folder:)`.
    var lastICloudSync: (signature: String, report: ICloudSyncReport)?
    /// Per synced skill, what it looked like after it last synced cleanly. A pass skips the ones
    /// that still look the same; see `syncICloud()`.
    var iCloudSkillSignatures: [String: String] = [:]
    /// iCloud Drive's Skills Atlas folder in this library's home. Fixture runs read their own home's.
    nonisolated public let defaultICloudFolder: URL
    /// The iCloud folder sync uses: the default, unless `prepareICloudFolder(_:)` was given another.
    var iCloudFolder: URL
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
        allowNotarizationLookup: Bool = false,
        allowPackageRecovery: Bool = true
    ) {
        discovery = Discovery(home: home, environment: environment, registry: registry, applications: applications)
        defaultICloudFolder = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs/Skills Atlas", directoryHint: .isDirectory)
        iCloudFolder = defaultICloudFolder
        self.stateDirectory = stateDirectory
        self.allowNotarizationLookup = allowNotarizationLookup
        self.allowPackageRecovery = allowPackageRecovery
        historyFile = stateDirectory.appending(path: "catalog.json")
        activityIndex = ActivityIndex(file: stateDirectory.appending(path: "activity.json"))
    }

    public func scan(project: URL? = nil, includePluginCache: Bool = false, iCloudEnabled: Bool = false,
                     allowLinkedManifests: Bool = true) -> Catalog {
        scan(project: project, includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled, allowLinkedManifests: allowLinkedManifests) { _ in true }
    }

    /// Scans only the roots `including` accepts. Callers that scan many project scopes use it to
    /// skip the personal roots they already have, which otherwise made each scope a full rescan.
    func scan(project: URL?, includePluginCache: Bool = false, iCloudEnabled: Bool = false,
              allowLinkedManifests: Bool = true, including: (SkillRoot) -> Bool) -> Catalog {
        scanBatch([ScanInput(project: project)], includePluginCache: includePluginCache, iCloudEnabled: iCloudEnabled,
                  allowLinkedManifests: allowLinkedManifests, including: including).catalog
    }

    struct ScanInput {
        let project: URL?
        var scope: LibraryScope? = nil
    }

    /// One history snapshot, physical package cache and identity pass for every scope.
    /// Installer attribution still uses the lock files local to each input.
    func scanBatch(_ inputs: [ScanInput], includePluginCache: Bool = false, iCloudEnabled: Bool = false,
                   allowLinkedManifests: Bool = true, including: (SkillRoot) -> Bool = { _ in true })
        -> (catalog: Catalog, scopes: [String: LibraryScope]) {
        var scopeByLocation: [String: LibraryScope] = [:]
        var skipsRoots = false
        var personalRoots = Set<String>()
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
        let receipts = Array((history.iCloud ?? [:]).values) + Array((history.iCloudFirstFormat ?? [:]).values)
        let cloudPaths = Set(receipts.filter { $0.removedLocally != true }.map(\.path))
        let globalOrigins = discovery.directoryOrigins(project: nil)
        let globalEntries = skillsCLIEntries()
        for input in inputs {
            let project = input.project
            let start = locations.count
            let directoryOrigins = discovery.directoryOrigins(project: project, global: globalOrigins)

            let localScopes: Set<SkillScope> = [.personal, .project]
            let roots = discovery.roots(project: project, includePluginCache: includePluginCache, projectOnly: project != nil && !personalRoots.isEmpty)
            if roots.contains(where: { !including($0) }) { skipsRoots = true }
            // When a custom folder also exposes a managed copy, keep its managed scope and protections.
            let orderedRoots = roots.filter { !localScopes.contains($0.scope) } + roots.filter { localScopes.contains($0.scope) }
            for root in orderedRoots where including(root) {
                if project == nil { personalRoots.insert(root.url.path) }
                else if personalRoots.contains(root.url.path) { continue }
                if exists(root.url), access(root.url.path, R_OK | X_OK) != 0 {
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
                        let readable = allowLinkedManifests ? try readableManifest(file) : folder.resolvingSymlinksInPath().appending(path: "SKILL.md")
                        let data = try PackageFileReader.read(root: readable.deletingLastPathComponent(),
                                                              path: readable.lastPathComponent, limit: PackageFileReader.manifestLimit)
                        let cached = scannedManifests[file.path]
                        let manifest: SkillManifest
                        if let cached, cached.digest == SHA256.hash(data: data) {
                            manifest = cached
                        } else {
                            manifest = try SkillManifest.read(data, fallback: folder.lastPathComponent)
                        }
                        nextManifests[file.path] = manifest
                        let realFolder = folder.resolvingSymlinksInPath()
                        let id = FileIdentity(realFolder)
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
                        let physical = realFolder.standardizedFileURL.path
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
                        // `gh skill install` keeps its record in SKILL.md, not a lock file.
                        let gitHubCLI = localScopes.contains(root.scope) ? GitHubCLIRecord(metadata: manifest.metadata) : nil
                        let origin = installed?.source ?? directoryOrigin ?? root.origin ?? gitHubCLI?.origin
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
                            provenance: Provenance.key(origin: origin, scope: root.scope)
                                ?? (origin != nil && origin == gitHubCLI?.origin ? gitHubCLI?.provenanceKey : nil),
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
            let range = start..<locations.count
            let details = installationDetails(for: Array(locations[range]), project: project, history: history, globalEntries: globalEntries)
            for index in range {
                let key = locations[index].id
                locations[index].attribution = details[key]?.attribution
                if locations[index].scope == .personal { scopeByLocation[key] = .personal }
                if locations[index].scope == .project, let scope = input.scope {
                    locations[index].projectID = scope.projectID
                    scopeByLocation[key] = scope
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
        var seenIssues = Set<String>()
        let catalog = Catalog(skills: SkillGrouping.group(locations), issues: issues.filter { seenIssues.insert($0.id).inserted })
        return (catalog, scopeByLocation)
    }

    public func inspect(folder: URL, allowLinkedManifest: Bool = true) throws -> SkillManifest {
        if allowLinkedManifest { return try loadManifest(folder, file: folder.appending(path: "SKILL.md")) }
        return try SkillManifest.read(PackageFileReader.manifestData(in: folder), fallback: folder.lastPathComponent)
    }

    public func instructions(for file: URL) throws -> SkillInstructions {
        try SkillInstructions.read(Data(contentsOf: readableManifest(file)))
    }

    /// Uses the physical location recorded during a scan. A subsequent symlink can't redirect the read.
    public func packageInstructions(in resolvedFolder: URL) throws -> SkillInstructions {
        try SkillInstructions.read(PackageFileReader.manifestData(in: resolvedFolder, requirePhysicalPackage: true))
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

    /// New installs and reviewed replacements share the same destination constraints.
    func checkedDestination(for manifest: SkillManifest, agent: Agent, project: URL?, source: URL?) throws -> URL {
        let name = manifest.name
        guard manifest.warning == nil, isInstallableSkillName(name)
        else { throw AtlasError("Check the name and description in SKILL.md. Use up to 64 lowercase letters, numbers, and hyphens for the name.") }
        try checkNameNotReserved(name, for: agent)

        let manager = FileManager.default
        let target = destination(for: name, agent: agent, project: project).standardizedFileURL
        let parent = target.deletingLastPathComponent()
        if let source {
            let resolved = parent.resolvingSymlinksInPath().path
            guard resolved != source.path, !resolved.hasPrefix(source.path + "/") else {
                throw AtlasError("Choose a destination outside the source skill folder.")
            }
        }
        if let project, !manager.fileExists(atPath: project.path) {
            throw AtlasError("Atlas can’t find this project folder. Choose the project again.")
        }
        return target
    }

    func install(
        manifest: SkillManifest, agent: Agent, project: URL?, origin: String, source: URL? = nil,
        reviewedFingerprint: String? = nil, provenance: ProvenanceRecord? = nil, stage: (URL) throws -> Void
    ) throws -> String {
        let name = manifest.name
        let manager = FileManager.default
        let target = try checkedDestination(for: manifest, agent: agent, project: project, source: source)
        let parent = target.deletingLastPathComponent()
        guard !exists(target) else { throw AtlasError("A folder already exists at \(target.path). Choose another agent or project.") }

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
        var cleanUp = true
        defer { if cleanUp { try? manager.removeItem(at: staging) } }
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
        let next = Seen(identity: identity, firstSeen: date,
                        installation: Installation(date: date, source: installOrigin, fingerprint: staged.fingerprint, provenance: provenance))
        try commitPackage(PendingPackage(target: target, staging: staging, previousIdentity: nil, previousDigest: nil, next: next),
                          history: &history, cleanUp: &cleanUp)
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
            try saveProgress(&history)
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

    /// The agents on this Mac, and the ones the person added.
    public func installedAgents() -> Set<Agent> {
        Set(agentStatuses().filter { $0.state != .supported }.map(\.definition.agent))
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
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size <= PackageFileReader.manifestLimit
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
        var truncated = false

        func visit(_ folder: URL, depth: Int, ancestors: Set<String>, resolvedPath: String? = nil) {
            let resolved = resolvedPath ?? folder.resolvingSymlinksInPath().path
            guard !ancestors.contains(resolved) else { return }
            guard budget > 0 else {
                truncated = true
                broken.append(ScanIssue(.tooManyFolders, path: root.url.path,
                                        "Atlas stopped after \(maxFolders.formatted()) folders, so some skills here may be missing. Check for links to large folders, such as your home folder."))
                return
            }
            budget -= 1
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
            let names: [String]
            do { names = try directoryNames(atPath: folder.path) }
            catch {
                broken.append(ScanIssue(.unreadableFolder, path: folder.path,
                                        "Atlas couldn’t list this skills folder. Check its permissions and refresh."))
                return
            }
            for name in names.sorted() where !name.hasPrefix(".") {
                if truncated { break }
                let child = folder.appending(path: name, directoryHint: .inferFromPath)
                if depth == 0 && root.excludedFolders.contains(child.lastPathComponent.lowercased()) { continue }
                let target = child.resolvingSymlinksInPath()
                guard isFolder(target) else {
                    if let linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: child.path),
                       !FileManager.default.fileExists(atPath: target.path) {
                        broken.append(ScanIssue(.brokenLink, path: child.path,
                                                "This link points to \(abbreviate(linkTarget)), which no longer exists. Remove the link or restore its target."))
                    }
                    continue
                }
                visit(child, depth: depth + 1, ancestors: next, resolvedPath: target.path)
            }
        }

        if exists(root.url) { visit(root.url, depth: 0, ancestors: []) }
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
        let history = try readHistory()
        guard history.pendingPackage != nil else { return history }
        guard allowPackageRecovery else {
            throw AtlasError("Open Skills Atlas to finish the interrupted package change.")
        }
        return try recoverPackage()
    }

    func readHistory() throws -> History {
        guard exists(historyFile) else { return History() }
        let data = try Data(contentsOf: historyFile)
        var history = try JSONDecoder().decode(History.self, from: data)
        history.revision = SHA256.hash(data: data)
        history.separateICloudFormats()
        return history
    }

    func saveHistory(_ history: History) throws {
        var snapshot = history
        try saveProgress(&snapshot)
    }

    /// Keep the new revision when a multi-step operation may write again.
    func saveProgress(_ history: inout History) throws {
        let fd = try transactionLock()
        defer { close(fd) }
        try writeLockedHistory(&history)
    }

    /// The caller holds the state directory lock. Compare against the bytes this
    /// particular snapshot came from, even if another read happened in the meantime.
    func writeLockedHistory(_ history: inout History) throws {
        let previous = exists(historyFile) ? try Data(contentsOf: historyFile) : nil
        guard history.revision == previous.map({ SHA256.hash(data: $0) }) else {
            throw AtlasError("Install history changed. Refresh the library before trying again.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(history)
        guard previous != data else { return }
        try data.write(to: historyFile, options: .atomic)
        history.revision = SHA256.hash(data: data)
    }

    struct History: Codable {
        private enum CodingKeys: String, CodingKey {
            case pendingPackage, locations, iCloud, iCloudFirstFormat, iCloudStopped
        }
        var revision: SHA256Digest?
        var pendingPackage: PendingPackage?
        var locations: [String: Seen] = [:]
        /// Synced skills by name.
        var iCloud: [String: CloudReceipt]?
        /// Receipts from the first iCloud format (one file per agent), by file name, until each
        /// skill's files move to the current format. See `ICloudSync.swift`.
        var iCloudFirstFormat: [String: CloudReceipt]?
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
