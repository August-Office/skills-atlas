import Foundation

struct Discovery {
    let home: URL
    let codexHome: URL
    let claudeHome: URL
    let configHome: URL
    let geminiHome: URL
    let globalSkillLock: URL

    init(home: URL, environment: [String: String]) {
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
        func directory(_ key: String, fallback: String) -> URL {
            if let path = environment[key], path.hasPrefix("/") {
                return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            }
            return home.resolvingSymlinksInPath().appending(path: fallback, directoryHint: .isDirectory)
        }
        codexHome = directory("CODEX_HOME", fallback: ".codex")
        claudeHome = directory("CLAUDE_CONFIG_DIR", fallback: ".claude")
        configHome = directory("XDG_CONFIG_HOME", fallback: ".config")
        geminiHome = directory("GEMINI_CLI_HOME", fallback: ".").appending(path: ".gemini").standardizedFileURL
        if let path = environment["XDG_STATE_HOME"], path.hasPrefix("/") {
            globalSkillLock = URL(fileURLWithPath: path).appending(path: "skills/.skill-lock.json")
        } else {
            globalSkillLock = self.home.appending(path: ".agents/.skill-lock.json")
        }
    }

    func installRoot(agent: Agent, project: URL?) -> URL {
        switch (agent, project) {
        case (.codex, let project):
            (project ?? home).appending(path: ".agents/skills")
        case (.claude, nil):
            claudeHome.appending(path: "skills")
        case (.cursor, nil):
            home.appending(path: ".cursor/skills")
        case (.gemini, nil):
            geminiHome.appending(path: "skills")
        case (.openCode, nil):
            configHome.appending(path: "opencode/skills")
        case (.claude, let project?):
            project.appending(path: ".claude/skills")
        case (.cursor, let project?):
            project.appending(path: ".cursor/skills")
        case (.gemini, let project?):
            project.appending(path: ".gemini/skills")
        case (.openCode, let project?):
            project.appending(path: ".opencode/skills")
        }
    }

    /// Agents that load a skill installed directly in `agent`'s install folder.
    func readers(ofInstallRootFor agent: Agent, project: URL?) -> [Agent] {
        let root = installRoot(agent: agent, project: project).standardizedFileURL
        let scope: SkillScope = project == nil ? .personal : .project
        guard let match = roots(project: project, includePluginCache: false)
            .first(where: { $0.scope == scope && $0.url.standardizedFileURL.path == root.path })
        else { return [agent] }
        let readers = agents(for: match, folder: root.appending(path: "skill", directoryHint: .isDirectory))
        return Agent.allCases.filter { readers.contains($0) || $0 == agent }
    }

    func roots(project: URL?, includePluginCache: Bool) -> [SkillRoot] {
        let globalClaude = installRoot(agent: .claude, project: nil)
        let legacyCodex = codexHome.appending(path: "skills")
        var roots = [
            SkillRoot(url: globalClaude, agents: [.claude, .cursor, .openCode], scope: .personal, excludedFolders: ["synced"]),
            SkillRoot(url: globalClaude.appending(path: "synced"), agents: [.claude], scope: .account, claudeNamespace: "anthropic-skills"),
            SkillRoot(url: installRoot(agent: .codex, project: nil), agents: [.codex, .cursor, .gemini, .openCode], scope: .personal, depth: 8),
            SkillRoot(url: legacyCodex, agents: [.codex, .cursor], scope: .personal, depth: 8),
            SkillRoot(url: legacyCodex.appending(path: ".system"), agents: [.codex], scope: .builtIn),
            SkillRoot(url: installRoot(agent: .cursor, project: nil), agents: [.cursor], scope: .personal, depth: 8),
            SkillRoot(url: installRoot(agent: .gemini, project: nil), agents: [.gemini], scope: .personal),
            SkillRoot(url: installRoot(agent: .openCode, project: nil), agents: [.openCode], scope: .personal, depth: 8)
        ]
        if let project {
            roots += [
                SkillRoot(url: installRoot(agent: .claude, project: project), agents: [.claude, .cursor, .openCode], scope: .project, excludedFolders: ["synced"]),
                SkillRoot(url: installRoot(agent: .codex, project: project), agents: [.codex, .cursor, .gemini, .openCode], scope: .project, depth: 8),
                SkillRoot(url: project.appending(path: ".codex/skills"), agents: [.cursor], scope: .project, depth: 8),
                SkillRoot(url: installRoot(agent: .cursor, project: project), agents: [.cursor], scope: .project, depth: 8),
                SkillRoot(url: installRoot(agent: .gemini, project: project), agents: [.gemini], scope: .project),
                SkillRoot(url: installRoot(agent: .openCode, project: project), agents: [.openCode], scope: .project, depth: 8)
            ]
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
        // Cursor and OpenCode recurse through compatible roots. Gemini only scans the root and
        // its immediate skill folders, and Codex doesn't use root manifests in this catalog.
        if folder.path == root.url.path {
            return root.agents.filter { $0 == .gemini }
        }
        if folder.deletingLastPathComponent().path != root.url.path {
            return root.agents.filter { $0 != .gemini }
        }
        return root.agents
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
