import Foundation

struct Discovery {
    let home: URL
    let codexHome: URL
    let claudeHome: URL
    let configHome: URL
    let geminiHome: URL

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

    private func claudePlugins(project: URL?) -> [SkillRoot] {
        let registry = claudeHome.appending(path: "plugins/installed_plugins.json")
        guard let data = try? Data(contentsOf: registry),
              let manifest = try? JSONDecoder().decode(PluginRegistry.self, from: data)
        else { return [] }

        return manifest.plugins.sorted { $0.key < $1.key }.flatMap { identifier, entries in
            entries.compactMap { entry -> SkillRoot? in
                guard let path = entry.installPath, path.hasPrefix("/") else { return nil }
                if let projectPath = entry.projectPath, project?.path != projectPath { return nil }
                if ["local", "project"].contains(entry.scope ?? ""), entry.projectPath == nil { return nil }
                let name = String(identifier.prefix { $0 != "@" })
                return SkillRoot(
                    url: URL(fileURLWithPath: path).appending(path: "skills"),
                    agents: [.claude], scope: .plugin, depth: 4, origin: identifier, claudeNamespace: name
                )
            }
        }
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

func exists(_ url: URL) -> Bool {
    (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
}
