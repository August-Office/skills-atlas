import Foundation

struct Discovery {
    let home: URL
    let environment: [String: String]
    let codexHome: URL
    let claudeHome: URL
    let geminiHome: URL
    let globalSkillLock: URL
    let registry: AgentRegistry
    let applications: ApplicationLookup

    init(home: URL, environment: [String: String], registry: AgentRegistry = .shared,
         applications: ApplicationLookup = .system) {
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
        self.environment = environment
        self.registry = registry
        self.applications = applications
        codexHome = Self.resolve(.environment("CODEX_HOME", fallback: ".codex", path: ""), home: self.home, environment: environment)
        claudeHome = Self.resolve(.environment("CLAUDE_CONFIG_DIR", fallback: ".claude", path: ""), home: self.home, environment: environment)
        geminiHome = Self.resolve(.environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini"), home: self.home, environment: environment)
        if let path = environment["XDG_STATE_HOME"], path.hasPrefix("/") {
            globalSkillLock = URL(fileURLWithPath: path).appending(path: "skills/.skill-lock.json")
        } else {
            globalSkillLock = self.home.appending(path: ".agents/.skill-lock.json")
        }
    }

    static func resolve(_ location: RootLocation, home: URL, environment: [String: String]) -> URL {
        func join(_ base: URL, _ path: String) -> URL {
            (path.isEmpty ? base : base.appending(path: path, directoryHint: .isDirectory)).standardizedFileURL
        }
        switch location {
        case .home(let path):
            return join(home, path)
        case .environment(let key, let fallback, let path):
            if let value = environment[key], value.hasPrefix("/") {
                return join(URL(fileURLWithPath: value, isDirectory: true), path)
            }
            return join(join(home, fallback), path)
        case .absolute(let path):
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
    }

    func resolve(_ location: RootLocation, project: URL? = nil) -> URL {
        if let project, case .home(let path) = location {
            return project.appending(path: path, directoryHint: .isDirectory).standardizedFileURL
        }
        return Self.resolve(location, home: home, environment: environment)
    }

    func installRoot(agent: Agent, project: URL?) -> URL {
        guard let definition = registry.definition(agent.rawValue) else {
            return home.appending(path: ".agents/skills")
        }
        if let project {
            return project.appending(path: definition.projectInstall, directoryHint: .isDirectory).standardizedFileURL
        }
        return resolve(definition.personalInstall)
    }

    /// Agents that load a skill installed directly in `agent`'s install folder.
    func readers(ofInstallRootFor agent: Agent, project: URL?) -> [Agent] {
        let root = installRoot(agent: agent, project: project).standardizedFileURL
        let scope: SkillScope = project == nil ? .personal : .project
        guard let match = roots(project: project, includePluginCache: false)
            .first(where: { $0.scope == scope && $0.url.standardizedFileURL.path == root.path })
        else { return [agent] }
        let readers = agents(for: match, folder: root.appending(path: "skill", directoryHint: .isDirectory))
        return registry.all.map(\.agent).filter { readers.contains($0) || $0 == agent }
    }

    /// Whether an agent appears to be installed on this Mac: a config folder or app exists, Launch
    /// Services knows its bundle identifier, or its command is on the search path.
    func isDetected(_ definition: AgentDefinition) -> Bool {
        let detection = definition.detection
        return detection.paths.contains { exists(resolve($0)) }
            || detection.bundleIDs.contains { applications.find($0) != nil }
            || detection.commands.contains { commandExists($0) }
    }

    /// Folders searched for command-line tools. A Finder-launched app gets a short `PATH`, so the usual
    /// install folders are added. With no `PATH` at all (a test environment), nothing is searched.
    var commandSearchPath: [URL] {
        guard let path = environment["PATH"] else { return [] }
        let listed = path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        let usual = ["/opt/homebrew/bin", "/usr/local/bin"]
            + [".local/bin", ".bun/bin", ".npm-global/bin", ".cargo/bin"].map { home.appending(path: $0).path }
        var seen = Set<String>()
        return (listed + usual).filter { seen.insert($0).inserted }.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func commandExists(_ name: String) -> Bool {
        commandSearchPath.contains { folder in
            let file = folder.appending(path: name).path
            return FileManager.default.isExecutableFile(atPath: file) && !isDirectory(URL(fileURLWithPath: file))
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// One root per physical folder, with every agent that reads it and how deep each one looks.
    func roots(project: URL?, includePluginCache: Bool) -> [SkillRoot] {
        struct Entry {
            var url: URL
            var scope: SkillScope
            var reach: [Agent: AgentReach] = [:]
            var namespace: String?
            var excluded: Set<String> = []
        }
        var entries: [String: Entry] = [:]
        var order: [String] = []
        func add(_ rule: RootRule, agent: Agent, url: URL, scope: SkillScope) {
            let key = url.path
            if entries[key] == nil {
                entries[key] = Entry(url: url, scope: rule.scope ?? scope)
                order.append(key)
            }
            var reach = entries[key]!.reach[agent] ?? AgentReach(depth: 0, readsRootManifest: false)
            reach.depth = max(reach.depth, rule.depth)
            reach.readsRootManifest = reach.readsRootManifest || rule.readsRootManifest
            entries[key]!.reach[agent] = reach
            entries[key]!.namespace = entries[key]!.namespace ?? rule.namespace
            entries[key]!.excluded.formUnion(rule.excludedFolders)
        }
        for definition in registry.all {
            for rule in definition.globalRoots {
                let url = resolve(rule.location)
                // A hand-edited agents.json can name the home folder. Scanning it would crawl everything.
                if definition.support == .custom, AgentSettings.coversHome(url, home: home) { continue }
                add(rule, agent: definition.agent, url: url, scope: .personal)
            }
            if let project {
                for rule in definition.projectRoots {
                    add(rule, agent: definition.agent, url: resolve(rule.location, project: project), scope: .project)
                }
            }
        }
        for directory in registry.customDirectories {
            let url = AgentSettings.expanded(directory.path, home: home)
            guard !AgentSettings.coversHome(url, home: home) else { continue }
            for id in directory.agents {
                guard let agent = registry.definition(id)?.agent else { continue }
                add(RootRule(.absolute(url.path), depth: directory.depth), agent: agent, url: url, scope: .personal)
            }
        }
        var roots = order.compactMap { key -> SkillRoot? in
            guard let entry = entries[key] else { return nil }
            return SkillRoot(
                url: entry.url, agents: registry.all.map(\.agent).filter { entry.reach[$0] != nil }, reach: entry.reach,
                scope: entry.scope, depth: entry.reach.values.map(\.depth).max() ?? 1,
                claudeNamespace: entry.namespace, excludedFolders: entry.excluded
            )
        }
        let layouts = Set(registry.all.flatMap(\.plugins).map(\.layout))
        for layout in PluginSource.Layout.allCases where layouts.contains(layout) {
            switch layout {
            case .claudeInstalledPlugins: roots += claudePlugins(project: project)
            case .geminiExtensions: roots += geminiExtensions(project: project)
            case .codexCache: if includePluginCache { roots += codexCache() }
            }
        }
        return roots
    }

    func watchTargets(project: URL?, includePluginCache: Bool) -> [URL] {
        var urls = roots(project: project, includePluginCache: includePluginCache).map(\.url)
        urls += [
            claudeHome.appending(path: "plugins/installed_plugins.json"),
            claudeHome.appending(path: "settings.json"),
            geminiHome.appending(path: "extensions"),
            geminiHome.appending(path: "settings.json"),
            globalSkillLock
        ]
        if let project {
            urls += [
                project.appending(path: ".claude/settings.json"),
                project.appending(path: ".claude/settings.local.json"),
                project.appending(path: ".gemini/settings.json"),
                project.appending(path: "skills-lock.json")
            ]
        }
        if includePluginCache {
            urls += [codexHome.appending(path: "plugins/cache"), codexHome.appending(path: "config.toml")]
        }
        return urls
    }

    func agents(for root: SkillRoot, folder: URL) -> [Agent] {
        guard !root.reach.isEmpty else { return root.agents }
        let depth = folder.standardizedFileURL.pathComponents.count - root.url.standardizedFileURL.pathComponents.count
        return root.agents.filter { agent in
            guard let reach = root.reach[agent] else { return false }
            return depth == 0 ? reach.readsRootManifest : depth <= reach.depth
        }
    }

    func directoryOrigins(project: URL?) -> [String: String] {
        var origins = directoryOrigins(lock: globalSkillLock, root: installRoot(agent: .codex, project: nil))
        if let project {
            let local = directoryOrigins(lock: project.appending(path: "skills-lock.json"),
                                         root: installRoot(agent: .codex, project: project))
            origins.merge(local) { _, projectOrigin in projectOrigin }
        }
        return origins
    }

    private func directoryOrigins(lock: URL, root: URL) -> [String: String] {
        let limit = 2 * 1024 * 1024
        guard let values = try? lock.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false,
              let handle = try? FileHandle(forReadingFrom: lock)
        else { return [:] }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd(), length <= limit,
              (try? handle.seek(toOffset: 0)) != nil,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit,
              let receipt = try? JSONDecoder().decode(DirectoryLock.self, from: data)
        else { return [:] }
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        return receipt.skills.reduce(into: [:]) { origins, pair in
            let (name, entry) = pair
            guard isInstallableSkillName(name), entry.sourceType == "github",
                  entry.source.components(separatedBy: "/").count == 2,
                  let page = DirectorySkill(source: entry.source, slug: entry.skillName ?? name)?.page
            else { return }
            origins[root.appending(path: name).path] = page.absoluteString
        }
    }

    private struct DirectoryLock: Decodable {
        struct Entry: Decodable {
            let source: String
            let sourceType: String
            let skillName: String?
        }

        let skills: [String: Entry]
    }

    private func claudePlugins(project: URL?) -> [SkillRoot] {
        let registry = claudeHome.appending(path: "plugins/installed_plugins.json")
        guard let data = try? Data(contentsOf: registry),
              let manifest = try? JSONDecoder().decode(PluginRegistry.self, from: data)
        else { return [] }

        let enabled = enabledClaudePlugins(project: project)
        return manifest.plugins.sorted { $0.key < $1.key }.flatMap { identifier, entries in
            entries.compactMap { entry -> SkillRoot? in
                guard let path = entry.installPath, path.hasPrefix("/") else { return nil }
                if let projectPath = entry.projectPath, project?.path != projectPath { return nil }
                if ["local", "project"].contains(entry.scope ?? ""), entry.projectPath == nil { return nil }
                let name = String(identifier.prefix { $0 != "@" })
                let availability: SkillAvailability = switch enabled[identifier] {
                case true?: .enabled
                case false?: .disabled
                case nil: .unknown
                }
                return SkillRoot(
                    url: URL(fileURLWithPath: path).appending(path: "skills"),
                    agents: [.claude], scope: .plugin, depth: 4, origin: identifier, claudeNamespace: name,
                    availability: availability
                )
            }
        }
    }

    /// Claude Code records plugin state as `"enabledPlugins": {"name@marketplace": true}` in its
    /// settings files. Project settings override user settings, and local settings override both.
    func enabledClaudePlugins(project: URL?) -> [String: Bool] {
        var files = [claudeHome.appending(path: "settings.json")]
        if let project {
            files += [project.appending(path: ".claude/settings.json"), project.appending(path: ".claude/settings.local.json")]
        }
        var result: [String: Bool] = [:]
        for file in files {
            guard let data = readConfigFile(file, limit: 1_048_576),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let plugins = object["enabledPlugins"] as? [String: Any]
            else { continue }
            for (identifier, value) in plugins {
                if let flag = value as? Bool { result[identifier] = flag }
            }
        }
        return result
    }

    private func codexCache() -> [SkillRoot] {
        let config = CodexConfig(file: codexHome.appending(path: "config.toml"))
        let rules = config?.skillRules()
        return children(codexHome.appending(path: "plugins/cache")).flatMap { market in
            children(market).flatMap { plugin in
                let identifier = "\(plugin.lastPathComponent)@\(market.lastPathComponent)"
                let active = CodexConfig.activeVersion(in: plugin)
                return children(plugin).map { version in
                    var root = SkillRoot(
                        url: version.appending(path: "skills"), agents: [.codex], scope: .cache, depth: 4,
                        origin: "\(identifier) · \(version.lastPathComponent)"
                    )
                    // Only the version Codex loads is enabled or disabled; the rest stay cached.
                    if version.lastPathComponent == active, let state = config?.pluginState(identifier) {
                        root.availability = state
                        root.skillSwitches = rules.map { .codex(namespace: codexPluginName(version), rules: $0) } ?? .unreadable
                    }
                    return root
                }
            }
        }
    }

    /// The plugin manifest name Codex puts before a plugin's skill names.
    private func codexPluginName(_ version: URL) -> String? {
        struct Manifest: Decodable { let name: String }
        guard let data = readSmallFile(version.appending(path: ".codex-plugin/plugin.json"), limit: 1 << 20),
              let name = (try? JSONDecoder().decode(Manifest.self, from: data))?.name, !name.isEmpty
        else { return nil }
        return name
    }

    /// Skills inside Gemini CLI extensions, with each extension's enabled state for the folder Gemini
    /// would run in: the project, or the home folder (Gemini's user scope) without one.
    private func geminiExtensions(project: URL?) -> [SkillRoot] {
        let folder = geminiHome.appending(path: "extensions")
        let enablement = GeminiEnablement(file: folder.appending(path: "extension-enablement.json"))
        var settingsFiles = [geminiHome.appending(path: "settings.json")]
        if let project { settingsFiles.append(project.appending(path: ".gemini/settings.json")) }
        let settings = GeminiSettings.verdict(files: settingsFiles)
        let scopes = project.map { [$0.path, $0.resolvingSymlinksInPath().path] } ?? [geminiHome.deletingLastPathComponent().path]

        return children(folder).compactMap { directory -> SkillRoot? in
            guard !directory.lastPathComponent.hasSuffix(".lock"),
                  (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { return nil }
            var location = directory
            if let data = readSmallFile(directory.appending(path: ".gemini-extension-install.json"), limit: 1 << 20),
               let metadata = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               metadata["type"] as? String == "link" {
                guard let source = metadata["source"] as? String, source.hasPrefix("/") else { return nil }
                location = URL(fileURLWithPath: source, isDirectory: true)
            }
            guard let data = readSmallFile(location.appending(path: "gemini-extension.json"), limit: 1 << 20),
                  let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let name = config["name"] as? String, !name.isEmpty
            else { return nil }

            var availability: SkillAvailability = .unknown
            var switches: SkillSwitches?
            let states = Set(scopes.map { enablement?.isEnabled(name, in: $0) })
            if states == [false] {
                availability = .disabled
            } else if states == [true] {
                switch settings {
                case .disabled: availability = .disabled
                case .unknown: availability = .unknown
                case .allowed(let disabled):
                    availability = .enabled
                    if !disabled.isEmpty { switches = .gemini(disabled: disabled) }
                }
            }
            return SkillRoot(
                url: location.appending(path: "skills", directoryHint: .isDirectory).standardizedFileURL,
                agents: [.gemini], reach: [.gemini: AgentReach(depth: 1, readsRootManifest: true)],
                scope: .plugin, depth: 1, origin: name, availability: availability, skillSwitches: switches
            )
        }
    }

    private struct PluginRegistry: Decodable {
        let plugins: [String: [Entry]]

        struct Entry: Decodable {
            let installPath: String?
            let scope: String?
            let projectPath: String?
        }
    }
}

/// Visible entries of `directory`, as paths below it. `directory` may be a link to a folder:
/// `contentsOfDirectory(at:)` fails on one with ENOTDIR, which hid every skill in a linked skills folder.
func children(_ directory: URL) -> [URL] {
    (try? directoryNames(atPath: directory.path))?
        .filter { !$0.hasPrefix(".") }
        .map { directory.appending(path: $0, directoryHint: .inferFromPath) }
        .sorted { $0.path < $1.path } ?? []
}

/// Reads a regular file no larger than `limit`, without following a link at the final component.
func readSmallFile(_ url: URL, limit: Int) -> Data? {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
          values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? .max) <= limit
    else { return nil }
    return try? Data(contentsOf: url)
}

/// Reads an agent's own settings file, following a link to it: dotfile managers such as GNU Stow
/// link files like `~/.claude/settings.json` into a repository. Files inside skill packages use
/// `readSmallFile`, which doesn't follow links.
func readConfigFile(_ url: URL, limit: Int) -> Data? {
    readSmallFile(url.resolvingSymlinksInPath(), limit: limit)
}

/// Whether something is at `url`, a dangling link included. One `lstat`: `attributesOfItem` also
/// reads extended attributes and catalog info, which made scans of a few hundred folders slow.
func exists(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
}

/// The `st_mode` of the item at `url` without following a final link, or nil when it's missing.
func fileMode(_ url: URL) -> mode_t? {
    var info = stat()
    return lstat(url.path, &info) == 0 ? info.st_mode : nil
}

/// Names in a folder, without `.` and `..`. Throws when it can't be opened. Plain `opendir` is much
/// cheaper than `contentsOfDirectory`, which goes through CFURLEnumerator. Like that call, it leaves
/// out AppleDouble `._` files, which archives made by `ditto` carry for extended attributes.
func directoryNames(atPath path: String) throws -> [String] {
    guard let directory = opendir(path) else {
        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: path])
    }
    defer { closedir(directory) }
    var names: [String] = []
    while let entry = readdir(directory) {
        let name = withUnsafePointer(to: &entry.pointee.d_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
        }
        if name != "." && name != ".." && !name.hasPrefix("._") { names.append(name) }
    }
    return names
}
