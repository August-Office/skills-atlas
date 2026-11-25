import Foundation

/// A skills folder the person added in Settings, and the agents that read it.
public struct CustomDirectory: Hashable, Codable, Sendable, Identifiable {
    public var id: String { path }
    public var path: String
    public var agents: [String]
    public var depth: Int

    public init(path: String, agents: [Agent], depth: Int = 1) {
        self.path = path
        self.agents = agents.map(\.rawValue)
        self.depth = max(1, min(depth, 8))
    }
}

/// An agent Atlas doesn't know, described by the folders it reads.
public struct CustomAgent: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Absolute paths, or paths starting with `~/`.
    public var globalDirectories: [String]
    /// Paths relative to a project folder.
    public var projectDirectories: [String]

    public init(name: String, globalDirectories: [String], projectDirectories: [String]) {
        id = AgentRegistry.customIdentifier(for: name)
        self.name = name
        self.globalDirectories = globalDirectories
        self.projectDirectories = projectDirectories
    }

    var definition: AgentDefinition {
        func location(_ path: String) -> RootLocation {
            path.hasPrefix("~/") ? .home(String(path.dropFirst(2))) : .absolute(path)
        }
        let globals = globalDirectories.map { RootRule(location($0)) }
        return AgentDefinition(
            agent: Agent(id), name: name, symbol: "puzzlepiece.extension", support: .custom,
            globalRoots: globals, projectRoots: projectDirectories.map { RootRule(.home($0)) },
            personalInstall: globals.first?.location ?? .home(".agents/skills"),
            projectInstall: projectDirectories.first ?? ".agents/skills",
            detection: AgentDetection(paths: globals.map(\.location))
        )
    }
}

/// Agent and folder settings, stored as `agents.json` in the Atlas state folder so they travel with backups.
public struct AgentSettings: Codable, Equatable, Sendable {
    public var version = 1
    public var customAgents: [CustomAgent] = []
    public var customDirectories: [CustomDirectory] = []

    public init(customAgents: [CustomAgent] = [], customDirectories: [CustomDirectory] = []) {
        self.customAgents = customAgents
        self.customDirectories = customDirectories
    }

    // Files written before the version field existed have none, and read as version 1.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decodeIfPresent(Int.self, forKey: .version) ?? 1
        customAgents = try values.decodeIfPresent([CustomAgent].self, forKey: .customAgents) ?? []
        customDirectories = try values.decodeIfPresent([CustomDirectory].self, forKey: .customDirectories) ?? []
    }

    /// The home folder with links resolved, which is how Discovery sees it.
    public static var defaultHome: URL { FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().standardizedFileURL }

    /// The folder a stored path names. `~/` paths count from `home`; `..` is resolved.
    static func expanded(_ path: String, home: URL) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            return home.appending(path: String(trimmed.dropFirst(trimmed == "~" ? 1 : 2)), directoryHint: .isDirectory).standardizedFileURL
        }
        return URL(fileURLWithPath: trimmed, isDirectory: true).standardizedFileURL
    }

    /// Whether `url` is the home folder, a folder that contains it, or the whole disk. Links are
    /// followed, so a link to the home folder counts. Scanning one would crawl every personal file.
    static func coversHome(_ url: URL, home: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let homePath = home.resolvingSymlinksInPath().standardizedFileURL.path
        return path == "/" || path == homePath || homePath.hasPrefix(path + "/")
    }

    /// The path as stored: standardised, with no trailing slash and no `..`. Paths inside the home
    /// folder keep the `~/` form they were written in.
    static func normalized(_ path: String, home: URL = defaultHome) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = expanded(trimmed, home: home)
        guard trimmed.hasPrefix("~/") else { return url.path }
        let prefix = home.path + "/"
        return url.path.hasPrefix(prefix) ? "~/" + url.path.dropFirst(prefix.count) : url.path
    }

    /// Two spellings of one folder, such as `~/skills` and its full path, or a link and its target.
    static func sameFolder(_ lhs: String, _ rhs: String, home: URL) -> Bool {
        expanded(lhs, home: home).resolvingSymlinksInPath().path == expanded(rhs, home: home).resolvingSymlinksInPath().path
    }

    @discardableResult
    static func checkedFolder(_ path: String, home: URL = defaultHome) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") else {
            throw AtlasError("Use a full path for \(trimmed.isEmpty ? "the folder" : trimmed).")
        }
        guard !coversHome(expanded(trimmed, home: home), home: home) else {
            throw AtlasError("Choose a skills folder, not your home folder or a folder that contains it.")
        }
        return normalized(trimmed, home: home)
    }

    /// Adds a folder that `agent` reads. A folder already in the list gains the agent.
    public mutating func addFolder(_ path: String, readBy agent: Agent, depth: Int = 1, home: URL = defaultHome) throws {
        let folder = try Self.checkedFolder(path, home: home)
        if let index = customDirectories.firstIndex(where: { Self.sameFolder($0.path, folder, home: home) }) {
            guard !customDirectories[index].agents.contains(agent.rawValue) else {
                throw AtlasError("\(abbreviate(folder)) is already read by \(agent.name).")
            }
            customDirectories[index].agents.append(agent.rawValue)
        } else {
            customDirectories.append(CustomDirectory(path: folder, agents: [agent], depth: depth))
        }
    }

    /// Adds a custom agent that reads `folder`. Names must differ once reduced to an identifier.
    public mutating func addCustomAgent(named name: String, folder: String, home: URL = defaultHome) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw AtlasError("Give the agent a name.") }
        guard AgentRegistry.customIdentifier(for: title) != "custom-" else { throw AtlasError("Use letters or numbers in the name.") }
        let agent = CustomAgent(name: title, globalDirectories: [try Self.checkedFolder(folder, home: home)], projectDirectories: [])
        guard !customAgents.contains(where: { $0.id == agent.id }) else {
            throw AtlasError("A custom agent called “\(title)” already exists.")
        }
        customAgents.append(agent)
    }

    public mutating func removeFolder(_ path: String) {
        customDirectories.removeAll { $0.path == path }
    }

    /// Removes a custom agent and stops custom folders from naming it. The folders stay in the list.
    public mutating func removeCustomAgent(_ id: String) {
        customAgents.removeAll { $0.id == id }
        for index in customDirectories.indices { customDirectories[index].agents.removeAll { $0 == id } }
    }
}

extension AgentRegistry {
    /// Applies settings: custom agents join the registry, and custom folders become extra roots for
    /// the agents named on them.
    func apply(_ settings: AgentSettings) {
        setCustomAgents(settings.customAgents.map(\.definition))
        setCustomDirectories(settings.customDirectories)
    }
}

extension Library {
    private var settingsFile: URL { stateDirectory.appending(path: "agents.json") }

    private static let damagedHelp = "Atlas left the file alone. Fix it, or move it aside to start over."

    /// Saved settings. Throws when `agents.json` exists but can't be read, so a damaged file is
    /// reported and never replaced.
    public func agentSettings() throws -> AgentSettings {
        let settings: AgentSettings?
        do {
            settings = try PortableJSON.read(AgentSettings.self, from: settingsFile)
        } catch {
            throw AtlasError("\(error.localizedDescription) \(Self.damagedHelp)")
        }
        guard let settings else { return AgentSettings() }
        guard settings.version == 1 else {
            throw AtlasError("agents.json is from a newer version of Atlas. \(Self.damagedHelp)")
        }
        return settings
    }

    /// Saves and applies agent settings. Takes effect on the next scan. Refuses to replace a damaged file.
    public func updateAgentSettings(_ settings: AgentSettings) throws {
        _ = try agentSettings()
        let home = discovery.home
        for directory in settings.customDirectories { try AgentSettings.checkedFolder(directory.path, home: home) }
        for agent in settings.customAgents {
            for path in agent.globalDirectories { try AgentSettings.checkedFolder(path, home: home) }
        }
        try PortableJSON.write(settings, to: settingsFile)
        discovery.registry.apply(settings)
    }

    /// Loads saved settings into the registry. Call once at launch. Returns the problem when the file
    /// can't be read; the registry then keeps only the built-in agents.
    @discardableResult
    public func loadAgentSettings() -> AtlasError? {
        do {
            discovery.registry.apply(try agentSettings())
            return nil
        } catch {
            return error as? AtlasError ?? AtlasError(error.localizedDescription)
        }
    }
}
