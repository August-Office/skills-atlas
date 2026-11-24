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
            detection: globals.map(\.location)
        )
    }
}

/// Agent and folder settings, stored as JSON in the Atlas state folder so they travel with backups.
public struct AgentSettings: Codable, Equatable, Sendable {
    public var customAgents: [CustomAgent] = []
    public var customDirectories: [CustomDirectory] = []

    public init(customAgents: [CustomAgent] = [], customDirectories: [CustomDirectory] = []) {
        self.customAgents = customAgents
        self.customDirectories = customDirectories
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

    public func agentSettings() -> AgentSettings {
        guard let data = readSmallFile(settingsFile, limit: 1_048_576),
              let settings = try? JSONDecoder().decode(AgentSettings.self, from: data)
        else { return AgentSettings() }
        return settings
    }

    /// Saves and applies agent settings. Takes effect on the next scan.
    public func updateAgentSettings(_ settings: AgentSettings) throws {
        for directory in settings.customDirectories where !directory.path.hasPrefix("/") && !directory.path.hasPrefix("~/") {
            throw AtlasError("Use a full path for \(directory.path).")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try encoder.encode(settings).write(to: settingsFile, options: .atomic)
        discovery.registry.apply(settings)
    }

    /// Loads saved settings into the registry. Call once at launch.
    public func loadAgentSettings() {
        discovery.registry.apply(agentSettings())
    }
}
