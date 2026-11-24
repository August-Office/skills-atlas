import Foundation

struct Discovery {
    let home: URL
    let environment: [String: String]
    let codexHome: URL
    let claudeHome: URL
    let geminiHome: URL
    let globalSkillLock: URL
    let registry: AgentRegistry

    init(home: URL, environment: [String: String], registry: AgentRegistry = .shared) {
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
        self.environment = environment
        self.registry = registry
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

    /// Whether an agent appears to be installed on this Mac.
    func isDetected(_ definition: AgentDefinition) -> Bool {
        definition.detection.contains { exists(resolve($0)) }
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
                add(rule, agent: definition.agent, url: resolve(rule.location), scope: .personal)
            }
            if let project {
                for rule in definition.projectRoots {
                    add(rule, agent: definition.agent, url: resolve(rule.location, project: project), scope: .project)
                }
            }
        }
        for directory in registry.customDirectories {
            let url = resolve(directory.path.hasPrefix("~/") ? .home(String(directory.path.dropFirst(2))) : .absolute(directory.path))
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
        roots += claudePlugins(project: project)
        if includePluginCache { roots += codexCache() }
        return roots
    }

    func watchTargets(project: URL?, includePluginCache: Bool) -> [URL] {
        var urls = roots(project: project, includePluginCache: includePluginCache).map(\.url)
        urls += [
            claudeHome.appending(path: "plugins/installed_plugins.json"),
            claudeHome.appending(path: "settings.json"),
            globalSkillLock
        ]
        if let project {
            urls += [
                project.appending(path: ".claude/settings.json"),
                project.appending(path: ".claude/settings.local.json"),
                project.appending(path: "skills-lock.json")
            ]
        }
        if includePluginCache { urls.append(codexHome.appending(path: "plugins/cache")) }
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
            guard let data = readSmallFile(file, limit: 1_048_576),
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
        children(codexHome.appending(path: "plugins/cache")).flatMap { market in
            children(market).flatMap { plugin in
                children(plugin).map { version in
                    SkillRoot(
                        url: version.appending(path: "skills"), agents: [.codex], scope: .cache, depth: 4,
                        origin: "\(plugin.lastPathComponent)@\(market.lastPathComponent) · \(version.lastPathComponent)"
                    )
                }
            }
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

func children(_ directory: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles]
    ))?.map { directory.appending(path: $0.lastPathComponent, directoryHint: .inferFromPath) }
        .sorted { $0.path < $1.path } ?? []
}

/// Reads a regular file no larger than `limit`, without following a link at the final component.
func readSmallFile(_ url: URL, limit: Int) -> Data? {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
          values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? .max) <= limit
    else { return nil }
    return try? Data(contentsOf: url)
}

func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
}
