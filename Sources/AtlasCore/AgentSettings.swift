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

    /// The path as stored: standardised, with no trailing slash. `~/` paths are kept as written.
    static func normalized(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("~/") { return trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed }
        return URL(fileURLWithPath: trimmed).standardizedFileURL.path
    }

    private static func checkedFolder(_ path: String) throws -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") else {
            throw AtlasError("Use a full path for \(trimmed.isEmpty ? "the folder" : trimmed).")
        }
        let folder = normalized(trimmed)
        guard folder != "/" else { throw AtlasError("Choose a skills folder, not the whole disk.") }
        return folder
    }

    /// Adds a folder that `agent` reads. A folder already in the list gains the agent.
    public mutating func addFolder(_ path: String, readBy agent: Agent, depth: Int = 1) throws {
        let folder = try Self.checkedFolder(path)
        if let index = customDirectories.firstIndex(where: { $0.path == folder }) {
            guard !customDirectories[index].agents.contains(agent.rawValue) else {
                throw AtlasError("\(abbreviate(folder)) is already read by \(agent.name).")
            }
            customDirectories[index].agents.append(agent.rawValue)
        } else {
            customDirectories.append(CustomDirectory(path: folder, agents: [agent], depth: depth))
        }
    }

    /// Adds a custom agent that reads `folder`. Names must differ once reduced to an identifier.
    public mutating func addCustomAgent(named name: String, folder: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw AtlasError("Give the agent a name.") }
        guard AgentRegistry.customIdentifier(for: title) != "custom-" else { throw AtlasError("Use letters or numbers in the name.") }
        let agent = CustomAgent(name: title, globalDirectories: [try Self.checkedFolder(folder)], projectDirectories: [])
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
        for directory in settings.customDirectories where !directory.path.hasPrefix("/") && !directory.path.hasPrefix("~/") {
            throw AtlasError("Use a full path for \(directory.path).")
        }
        for agent in settings.customAgents {
            for path in agent.globalDirectories where !path.hasPrefix("/") && !path.hasPrefix("~/") {
                throw AtlasError("Use a full path for \(path).")
            }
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
