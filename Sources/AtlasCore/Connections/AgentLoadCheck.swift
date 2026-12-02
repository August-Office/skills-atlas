import Foundation

/// The skills an agent itself says it loaded.
///
/// Everything else in Atlas is worked out from folders and settings. This asks the agent, by starting
/// it for a moment without a prompt: Claude Code answers an `initialize` request with its commands,
/// and Codex's app server has `skills/list`. Neither runs a model. Claude Code starts with hooks and
/// MCP servers off, because it would otherwise run a person's SessionStart hooks, and both start in an
/// empty folder, so no project's settings apply.
public struct AgentLoadReport: Sendable {
    public let agent: Agent
    public let checkedAt: Date
    /// Claude Code: the commands it lists and their other names, without its own built-in ones.
    var names: Set<String> = []
    /// Codex: each SKILL.md it found, after following links, and whether it's on.
    var files: [String: Bool] = [:]
    /// Codex: why it couldn't load a SKILL.md.
    var errors: [String: String] = [:]
    /// Claude Code's `skillOverrides`: skills its settings turn off or hide.
    var overrides: [String: String] = [:]
}

#if DEBUG
extension AgentLoadReport {
    /// A made-up answer, for screenshots.
    public init(sample agent: Agent, names: Set<String> = [], files: [String: Bool] = [:]) {
        self.init(agent: agent, checkedAt: AtlasClock.now, names: names, files: files)
    }
}
#endif

public enum AgentLoadState: Equatable, Sendable {
    case loaded
    /// Claude Code leaves skills only it can start out of the list Atlas can ask for.
    case notListed
    case off
    case failed(String)
    case missing
}

extension AgentLoadReport {
    /// What the agent said about a skill, or nil when it can't say: no copy it would read from an
    /// empty folder, or a copy that's newer than the answer.
    public func state(of skill: Skill) -> AgentLoadState? {
        let copies = skill.locations.filter { copy in
            copy.agents.contains(agent) && copy.scope != .project
                && (copy.scope != .cache || copy.availability == .enabled)
        }
        guard !copies.isEmpty, copies.allSatisfy({ changed($0) <= checkedAt }) else { return nil }
        let states = copies.map(state)
        // One copy that loads is enough. After that, the most useful reason.
        let order: [(AgentLoadState) -> Bool] = [
            { $0 == .loaded }, { if case .failed = $0 { true } else { false } }, { $0 == .off }, { $0 == .notListed },
        ]
        for wanted in order {
            if let found = states.first(where: wanted) { return found }
        }
        return .missing
    }

    private func changed(_ copy: SkillLocation) -> Date {
        // An install or an edit after the check makes the answer old. A file date in the future doesn't.
        [copy.installedAt, copy.modifiedAt, copy.folderCreatedAt].compactMap { $0 }.filter { $0 <= AtlasClock.now }.max() ?? .distantPast
    }

    private func state(_ copy: SkillLocation) -> AgentLoadState {
        if agent == .codex {
            let file = copy.file.resolvingSymlinksInPath().standardizedFileURL.path
            if let enabled = files[file] { return enabled ? .loaded : .off }
            return errors[file].map(AgentLoadState.failed) ?? .missing
        }
        let name = copy.manifest.name
        if overrides[name] == "off" || overrides[copy.folder.lastPathComponent] == "off" { return .off }
        // A synced skill is listed by its full name when a built-in command has the short one.
        let full = copy.namespace.map { "\($0):\(name)" }
        if names.contains(copy.commandName) || full.map(names.contains) == true { return .loaded }
        return [.agentOnly, .nobody].contains(copy.manifest.invocation) ? .notListed : .missing
    }
}

extension SkillLocation {
    /// What a person types after `/` in Claude Code: the name in SKILL.md, after the plugin's name.
    public var commandName: String {
        scope == .plugin ? namespace.map { "\($0):\(manifest.name)" } ?? manifest.name : manifest.name
    }
}

/// How to ask each agent, and how to read its answer.
enum AgentLoadQuestion {
    static let agents: [Agent] = [.claude, .codex]

    static func arguments(_ agent: Agent) -> [String] {
        switch agent {
        case .claude:
            ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence",
             "--strict-mcp-config", "--setting-sources", "user", "--settings", #"{"disableAllHooks":true}"#]
        default: ["app-server"]
        }
    }

    static func messages(_ agent: Agent, folder: URL) -> [[String: Any]] {
        switch agent {
        case .claude:
            [["type": "control_request", "request_id": "atlas", "request": ["subtype": "initialize"]]]
        default:
            [["jsonrpc": "2.0", "id": 0, "method": "initialize", "params": ["clientInfo": ["name": "skills_atlas", "version": AtlasVersion.current]]],
             ["jsonrpc": "2.0", "method": "initialized"],
             ["jsonrpc": "2.0", "id": 1, "method": "skills/list", "params": ["cwds": [folder.path]]]]
        }
    }

    /// The report in one line of output, or nil when the line is something else.
    static func report(_ agent: Agent, line: Data, at date: Date) throws -> AgentLoadReport? {
        guard let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return nil }
        var report = AgentLoadReport(agent: agent, checkedAt: date)
        switch agent {
        case .claude:
            guard object["type"] as? String == "control_response", let outer = object["response"] as? [String: Any] else { return nil }
            guard let commands = (outer["response"] as? [String: Any])?["commands"] as? [[String: Any]] else {
                throw AtlasError("This version of Claude Code can’t list its skills. Update it and try again.")
            }
            for command in commands where command["builtin"] as? Bool != true {
                if let name = command["name"] as? String { report.names.insert(name) }
                report.names.formUnion(command["aliases"] as? [String] ?? [])
            }
        default:
            guard object["id"] as? Int == 1 else { return nil }
            guard let data = (object["result"] as? [String: Any])?["data"] as? [[String: Any]] else {
                throw AtlasError("This version of Codex can’t list its skills. Update it and try again.")
            }
            func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
            for entry in data {
                for skill in entry["skills"] as? [[String: Any]] ?? [] {
                    guard let path = skill["path"] as? String else { continue }
                    report.files[resolved(path)] = skill["enabled"] as? Bool ?? true
                }
                for error in entry["errors"] as? [[String: Any]] ?? [] {
                    guard let path = error["path"] as? String else { continue }
                    report.errors[resolved(path)] = error["message"] as? String ?? "Codex couldn’t read it."
                }
            }
        }
        return report
    }
}

extension Library {
    /// The agents Atlas can ask: ones whose command is on this Mac.
    public func askableAgents() -> [Agent] {
        AgentLoadQuestion.agents.filter { command(for: $0) != nil }
    }

    /// Starts the agent for a moment and asks which skills it loaded. `shell` holds the folder
    /// variables from the person's login shell, so the agent reads the folders it would in a terminal.
    public func askLoadedSkills(_ agent: Agent, shell: [String: String] = [:], timeout: Duration = .seconds(30)) async throws -> AgentLoadReport {
        guard AgentLoadQuestion.agents.contains(agent), let executable = command(for: agent) else {
            throw AtlasError("Atlas couldn’t find \(agent.name)’s command on this Mac.")
        }
        let folder = try makePrivateDirectory(prefix: "ask")
        defer { try? FileManager.default.removeItem(at: folder) }
        let inherited = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG"] + ShellEnvironment.variables
        var environment = shell
        for key in inherited { if let value = discovery.environment[key] { environment[key] = value } }
        environment["PATH"] = discovery.commandSearchPath.map(\.path).joined(separator: ":")
        let input = try AgentLoadQuestion.messages(agent, folder: folder)
            .map { try JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +)
        var report = try await ProcessRunner.exchange(
            executable, arguments: AgentLoadQuestion.arguments(agent), environment: environment, input: input,
            directory: folder, timeout: timeout
        ) { try AgentLoadQuestion.report(agent, line: $0, at: AtlasClock.now) }
        if agent == .claude { report.overrides = claudeSkillOverrides() }
        return report
    }

    private func command(for agent: Agent) -> URL? {
        guard let name = discovery.registry.definition(agent.rawValue)?.detection.commands.first else { return nil }
        return discovery.commandSearchPath.lazy.map { $0.appending(path: name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) && !isFolder($0) }
    }

    private func claudeSkillOverrides() -> [String: String] {
        guard let data = readConfigFile(discovery.claudeHome.appending(path: "settings.json"), limit: 1_048_576),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return object["skillOverrides"] as? [String: String] ?? [:]
    }
}
