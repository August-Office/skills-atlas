import Foundation

/// An agent that is running now, so Atlas can remind the person to restart it after a change to
/// the skills it loads. Agents read skills when a session starts, so a running one keeps the old set.
public struct RunningAgent: Identifiable, Hashable, Sendable {
    public var id: String { agent.rawValue }
    public let agent: Agent
    public let name: String
    /// The Mac app the agent runs in, so Atlas can bring it forward. Nil for a command-line agent.
    public let app: URL?

    public init(agent: Agent, name: String, app: URL?) {
        self.agent = agent
        self.name = name
        self.app = app
    }
}

extension RunningAgents {
    /// Agents among `definitions` with at least one process running. Agents Atlas also connects
    /// MCP servers to use the same checks as MCP settings; the rest are matched by the apps and
    /// commands their definition lists for detection. Agents that run inside an editor as an
    /// extension count as running with that editor only when they're in `extensionsFound`, since an
    /// open editor says nothing about which extensions it has.
    public func running(_ definitions: [AgentDefinition], extensionsFound: Set<Agent> = []) -> [RunningAgent] {
        let processes = list()
        guard !processes.isEmpty else { return [] }
        return definitions.compactMap { definition in
            let hosted = extensionsFound.contains(definition.agent)
            let matched = processes.filter { Self.matches(definition, $0, inEditor: hosted) }
            guard !matched.isEmpty else { return nil }
            return RunningAgent(agent: definition.agent, name: definition.name, app: matched.lazy.compactMap(Self.appBundle).first)
        }
    }

    static func matches(_ definition: AgentDefinition, _ process: RunningProcess, inEditor: Bool = false) -> Bool {
        if let client = MCPClient.all.first(where: { $0.agent == definition.agent }) { return matches(client, process) }
        let name = (process.path as NSString).lastPathComponent
        let invoked = process.arguments.first.map { ($0 as NSString).lastPathComponent } ?? ""
        let commands = Set(definition.detection.commands)
        if commands.contains(name) || commands.contains(invoked) { return true }
        // A script run by Node.js or Bun names its command in the first argument.
        if name == "node" || name == "bun" || name.hasPrefix("node"),
           let script = process.arguments.dropFirst().first.map({ ($0 as NSString).lastPathComponent }), commands.contains(script) {
            return true
        }
        return appNames(definition, inEditor: inEditor).contains { process.path.contains("/\($0).app/Contents/MacOS/") }
    }

    /// Agents that usually run as an extension, with the editors they run in.
    static let editorHosts: [Agent: [String]] = [
        .cline: ["Visual Studio Code"], .roo: ["Visual Studio Code"], .continueDev: ["Visual Studio Code"],
        .copilot: ["Visual Studio Code"], .kilo: ["Visual Studio Code"],
        .junie: ["IntelliJ IDEA", "IntelliJ IDEA CE", "IntelliJ IDEA Ultimate", "PyCharm", "PyCharm CE", "PyCharm Professional",
                 "WebStorm", "GoLand", "PhpStorm", "RubyMine", "RustRover", "CLion", "Rider", "Android Studio"]
    ]
    public static let editorExtensions = Set(editorHosts.keys)

    /// App bundles that show an agent is running, plus its editors for an extension that is installed.
    static func appNames(_ definition: AgentDefinition, inEditor: Bool) -> [String] {
        let listed = definition.detection.paths.compactMap { location -> String? in
            guard case .absolute(let path) = location, path.hasSuffix(".app") else { return nil }
            return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        return listed + (inEditor ? editorHosts[definition.agent] ?? [] : [])
    }

    /// The `.app` bundle a process runs from, when it is a Mac app rather than a command.
    static func appBundle(_ process: RunningProcess) -> URL? {
        guard let range = process.path.range(of: ".app/Contents/MacOS/") else { return nil }
        return URL(fileURLWithPath: String(process.path[..<range.lowerBound]) + ".app", isDirectory: true)
    }
}

extension Library {
    /// Which of `agents` are running now. Reads this user's process list only; see `RunningAgents`.
    public func runningAgents(among agents: Set<Agent>, processes: RunningAgents = .system) -> [RunningAgent] {
        guard !agents.isEmpty else { return [] }
        let definitions = discovery.registry.all.filter { agents.contains($0.agent) }
        let extensions = Set(definitions.filter { RunningAgents.editorExtensions.contains($0.agent) && discovery.isDetected($0) }.map(\.agent))
        return processes.running(definitions, extensionsFound: extensions)
    }
}

extension Array where Element == RunningAgent {
    /// "Claude Code and Grok Build are running. Restart them to pick up the change."
    public var restartReminder: String? {
        guard !isEmpty else { return nil }
        let names = ListFormatter.localizedString(byJoining: map(\.name))
        return count == 1
            ? "\(names) is running. Restart it to pick up the change."
            : "\(names) are running. Restart them to pick up the change."
    }
}
