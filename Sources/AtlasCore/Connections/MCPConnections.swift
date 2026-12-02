import Foundation

// Connecting agents to `atlas mcp`, the read-only Model Context Protocol server that ships in
// the app. Atlas adds or removes one entry, named `skills-atlas`, in an agent's own MCP settings
// and leaves everything else as it was. Formats come from each vendor's documentation:
//
// - Claude Code: `mcpServers` in ~/.claude.json, the user scope `claude mcp add -s user` writes.
//   https://docs.anthropic.com/en/docs/claude-code/mcp
// - Codex: `[mcp_servers.<name>]` in $CODEX_HOME/config.toml. https://developers.openai.com/codex/mcp
// - Grok Build: `mcpServers` in ~/.cursor/mcp.json. https://docs.grok.com/build/agents-window/mcp
// - Gemini CLI: `mcpServers` in ~/.gemini/settings.json. https://github.com/google-gemini/gemini-cli
// - Devin: `mcpServers` in $XDG_CONFIG_HOME/devin/mcp_config.json, by default under ~/.config. https://docs.devin.ai/desktop/cascade/mcp
//
// Other agents get a snippet to paste: their files allow comments (OpenCode, VS Code), or their
// documented format is still changing, and Atlas never rewrites a file it can't read exactly.

/// How Atlas's server is started: the `atlas` binary inside the app, with `mcp`.
public struct MCPServerCommand: Equatable, Sendable {
    public let executable: String
    public let arguments: [String]

    public init(executable: String, arguments: [String] = ["mcp"]) {
        self.executable = executable
        self.arguments = arguments
    }
}

public struct MCPClient: Identifiable, Hashable, Sendable {
    public enum Format: Hashable, Sendable {
        /// A JSON object of servers under `key`; `type` is added to each entry when set.
        case json(key: String, type: String?)
        /// A TOML table per server under `mcp_servers`.
        case codexTOML
    }

    public var id: String { agent.rawValue }
    public let agent: Agent
    public var name: String { agent.name }
    let file: RootLocation
    let format: Format

    public static let serverName = "skills-atlas"

    /// Whether the agent rewrites this file while it runs, which can drop an entry added meanwhile.
    /// Claude Code keeps its whole state in ~/.claude.json and saves it from memory.
    public var rewritesSettingsWhileRunning: Bool { agent == .claude }

    /// The environment variable that moves this client's settings folder, if any.
    public var folderVariable: String? {
        if case .environment(let key, _, _) = file { key } else { nil }
    }

    public static let all: [MCPClient] = [
        MCPClient(agent: .claude,
                  file: .environment("CLAUDE_CONFIG_DIR", fallback: "", path: ".claude.json"), format: .json(key: "mcpServers", type: "stdio")),
        MCPClient(agent: .codex,
                  file: .environment("CODEX_HOME", fallback: ".codex", path: "config.toml"), format: .codexTOML),
        MCPClient(agent: .cursor, file: .home(".cursor/mcp.json"), format: .json(key: "mcpServers", type: nil)),
        MCPClient(agent: .gemini,
                  file: .environment("GEMINI_CLI_HOME", fallback: "", path: ".gemini/settings.json"), format: .json(key: "mcpServers", type: nil)),
        MCPClient(agent: .devin,
                  file: .environment("XDG_CONFIG_HOME", fallback: ".config", path: "devin/mcp_config.json"), format: .json(key: "mcpServers", type: nil))
    ]
}

public enum MCPConnectionState: Equatable, Sendable {
    /// The settings start this app's server.
    case connected
    /// There's a `skills-atlas` entry, but it starts something else, usually an older copy of
    /// the app in another folder.
    case otherCommand(String)
    /// The entry starts this copy of Atlas, with other options, such as `--no-file-contents`.
    case otherOptions(String)
    case notConnected
    /// Atlas can't read the settings file exactly, so it won't change it.
    case unreadable(String)
}

public struct MCPClientStatus: Identifiable, Equatable, Sendable {
    public var id: String { client.id }
    public let client: MCPClient
    public let file: URL
    public let fileExists: Bool
    public let state: MCPConnectionState
    /// Set when the file's location came from this variable in the person's login shell.
    public var variableFromShell: String? = nil

    /// Identifies an entry Atlas added: the client and the file it went into.
    public var memoryKey: String { "\(client.id)|\(file.path)" }
}

/// Which entries Atlas added, so one that disappears later reads as removed, not as never added.
/// The app keeps the keys in its preferences.
public struct MCPConnectionMemory: Equatable, Sendable {
    public private(set) var keys: Set<String>

    public init(keys: Set<String> = []) { self.keys = keys }

    /// The entry was there, starting this app's server, and now it's gone.
    public func wasRemoved(_ status: MCPClientStatus) -> Bool {
        status.state == .notConnected && keys.contains(status.memoryKey)
    }

    /// Call after Atlas itself wrote the entry. Entries found in a file are never remembered: one
    /// the person added by hand and later deleted isn't the agent's doing.
    public mutating func remember(_ status: MCPClientStatus) { keys.insert(status.memoryKey) }
    public mutating func forget(_ status: MCPClientStatus) { keys.remove(status.memoryKey) }
}

/// What a connect or disconnect will do, shown before it happens.
public struct MCPConfigChange: Equatable, Sendable {
    public enum Action: Sendable { case connect, disconnect }
    public let client: MCPClient
    public let action: Action
    public let file: URL
    /// Whether the file doesn't exist yet and will be created.
    public let createsFile: Bool
    /// The entry as it will appear in the file, or the one that will be removed.
    public let entry: String
    /// Whether the agent seemed to be running when the preview was made.
    public var agentIsRunning = false
}

struct MCPConnections {
    let home: URL
    let environment: [String: String]
    let backups: URL
    /// Variables from the login shell, already part of `environment`, kept to label where a path came from.
    var shellValues: [String: String] = [:]
    var processEnvironment: [String: String] = [:]
    static let keptBackups = 5

    init(home: URL, environment: [String: String], backups: URL, shellValues: [String: String] = [:]) {
        self.home = home
        // Shell values fill in what a Finder-launched app's own environment lacks.
        self.environment = environment.merging(shellValues) { _, shell in shell }
        self.backups = backups
        self.shellValues = shellValues
        processEnvironment = environment
    }

    /// Size, modification time and file number of each settings file, to notice changes cheaply.
    func signature() -> String {
        MCPClient.all.map { client in
            var info = stat()
            let path = file(for: client).path
            guard stat(path, &info) == 0 else { return "\(path):-" }
            return "\(path):\(info.st_size):\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec):\(info.st_ino)"
        }.joined(separator: "\n")
    }

    func file(for client: MCPClient) -> URL {
        Discovery.resolve(client.file, home: home, environment: environment)
    }

    func status(of client: MCPClient, command: MCPServerCommand) -> MCPClientStatus {
        let url = file(for: client)
        let exists = FileManager.default.fileExists(atPath: url.path)
        let state: MCPConnectionState
        do {
            if let found = try currentEntry(client, in: try read(url)) {
                let text = ([found.executable] + found.arguments).joined(separator: " ")
                state = found == command ? .connected
                    : found.executable == command.executable ? .otherOptions(text) : .otherCommand(text)
            } else {
                state = .notConnected
            }
        } catch {
            state = .unreadable(error.localizedDescription)
        }
        var status = MCPClientStatus(client: client, file: url, fileExists: exists, state: state)
        if let variable = client.folderVariable, let value = shellValues[variable], value != processEnvironment[variable] {
            status.variableFromShell = variable
        }
        return status
    }

    func preview(_ action: MCPConfigChange.Action, _ client: MCPClient, command: MCPServerCommand) throws -> MCPConfigChange {
        let url = file(for: client)
        let text = try read(url)
        let entry: String
        switch action {
        case .connect:
            entry = Self.entryText(client, command: command)
        case .disconnect:
            guard let found = try currentEntry(client, in: text) else {
                throw AtlasError("\(client.name) isn’t connected to Skills Atlas.")
            }
            entry = Self.entryText(client, command: found)
        }
        return MCPConfigChange(client: client, action: action, file: url,
                               createsFile: action == .connect && !FileManager.default.fileExists(atPath: url.path), entry: entry)
    }

    /// Applies a change to the file as it is now, after copying it to the backups folder.
    func apply(_ action: MCPConfigChange.Action, _ client: MCPClient, command: MCPServerCommand) throws {
        // Write through a link to the real file, so a dotfiles setup keeps its link.
        let url = file(for: client).resolvingSymlinksInPath()
        let original = try read(url)
        let current = try currentEntry(client, in: original)
        if action == .disconnect, current == nil { return }
        if action == .connect, current == command { return }
        let updated: String
        switch (client.format, action) {
        case (.json(let key, let type), .connect):
            updated = try Self.settingJSON(original, key: key, entry: Self.jsonEntry(command, type: type))
        case (.json(let key, _), .disconnect):
            updated = try Self.settingJSON(original, key: key, entry: nil)
        case (.codexTOML, .connect):
            updated = Self.settingTOML(original, entry: Self.tomlEntry(command))
        case (.codexTOML, .disconnect):
            updated = Self.settingTOML(original, entry: nil)
        }
        // Read the new text the way the agent will before anything is written. It must parse:
        // a file that no longer parses has no entry either, and must never pass as a disconnect.
        let unsafe = AtlasError("Atlas couldn’t make this change to \(url.lastPathComponent) safely, so it left the file alone. Change the entry by hand.")
        let check: MCPServerCommand?
        do { check = try currentEntry(client, in: updated) } catch { throw unsafe }
        guard action == .connect ? check == command : check == nil else { throw unsafe }
        if let original, !original.isEmpty { try backUp(original, client: client, extension: url.pathExtension) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.replace(url, with: Data(updated.utf8))
    }

    /// Replaces `url` atomically without ever making it more readable than it was. The new text
    /// goes to a temporary file beside it, created with the original's permissions (owner-only for
    /// a new file: settings can hold API keys), then renamed over it. `Data.write(.atomic)` would
    /// create the replacement with the umask's 0644 and leave the original mode to a later chmod.
    static func replace(_ url: URL, with data: Data) throws {
        var info = stat()
        let mode: mode_t = lstat(url.path, &info) == 0 ? info.st_mode & 0o7777 & ~mode_t(S_ISUID | S_ISGID) : 0o600
        let temporary = url.deletingLastPathComponent()
            .appending(path: ".\(url.lastPathComponent).atlas-\(UUID().uuidString.prefix(8)).tmp")
        let failure = AtlasError("Atlas couldn’t save \(url.lastPathComponent), so it left the file as it was.")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw failure }
        var written = false
        defer { if !written { unlink(temporary.path) } }
        // open() applies the umask, which could only narrow the mode; fchmod sets it exactly.
        guard fchmod(descriptor, mode) == 0 else { close(descriptor); throw failure }
        let ok = data.withUnsafeBytes { buffer -> Bool in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if count < 0 { if errno == EINTR { continue }; return false }
                offset += count
            }
            return true
        }
        guard ok, fsync(descriptor) == 0 else { close(descriptor); throw failure }
        guard close(descriptor) == 0, rename(temporary.path, url.path) == 0 else { throw failure }
        written = true
    }

    // MARK: Reading

    private func read(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw AtlasError("\(url.lastPathComponent) isn’t UTF-8 text.")
        }
        return text
    }

    private func currentEntry(_ client: MCPClient, in text: String?) throws -> MCPServerCommand? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        switch client.format {
        case .json(let key, _):
            let root: OrderedJSON
            do { root = try OrderedJSON.parse(Data(text.utf8)) } catch {
                throw AtlasError("It isn’t plain JSON (it may have comments), so Atlas won’t change it.")
            }
            guard root.members != nil else { throw AtlasError("It doesn’t hold a JSON object.") }
            guard let entry = root[key]?[MCPClient.serverName] else { return nil }
            guard let command = entry.string("command") else { return MCPServerCommand(executable: "?", arguments: []) }
            return MCPServerCommand(executable: command, arguments: entry.strings("args") ?? [])
        case .codexTOML:
            let root: [String: TOMLValue]
            do { root = try TOMLReader.parse(text) } catch let error as TOMLError {
                throw AtlasError("Line \(error.line): \(error.message).")
            }
            guard case .table(let servers)? = root["mcp_servers"],
                  case .table(let entry)? = servers[MCPClient.serverName] else { return nil }
            guard case .string(let command)? = entry["command"] else { return MCPServerCommand(executable: "?", arguments: []) }
            var arguments: [String] = []
            if case .array(let items)? = entry["args"] {
                arguments = items.compactMap { if case .string(let text) = $0 { text } else { nil } }
            }
            return MCPServerCommand(executable: command, arguments: arguments)
        }
    }

    // MARK: Writing

    static func jsonEntry(_ command: MCPServerCommand, type: String?) -> OrderedJSON {
        var members: [OrderedJSON.Member] = []
        func add(_ key: String, _ value: OrderedJSON) {
            members.append(.init(key: key, rawKey: OrderedJSON.stringToken(key), value: value))
        }
        if let type { add("type", .scalar(OrderedJSON.stringToken(type))) }
        add("command", .scalar(OrderedJSON.stringToken(command.executable)))
        add("args", .array(command.arguments.map { .scalar(OrderedJSON.stringToken($0)) }))
        return .object(members)
    }

    static func settingJSON(_ text: String?, key: String, entry: OrderedJSON?) throws -> String {
        var root: OrderedJSON = .object([])
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            root = try OrderedJSON.parse(Data(text.utf8))
        }
        guard root.members != nil else { throw AtlasError("The settings file doesn’t hold a JSON object.") }
        if let entry {
            root.setValue(.object([]), forKey: key, at: [], onlyIfMissing: true)
            root.setValue(entry, forKey: MCPClient.serverName, at: [key])
        } else {
            guard root[key]?[MCPClient.serverName] != nil else { return text ?? "" }
            root.setValue(nil, forKey: MCPClient.serverName, at: [key])
        }
        let ending = text.map { $0.hasSuffix("\n") } ?? true
        return root.serialized() + (ending ? "\n" : "")
    }

    static func tomlString(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F: out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    static func tomlEntry(_ command: MCPServerCommand) -> String {
        """
        [mcp_servers.\(MCPClient.serverName)]
        command = \(tomlString(command.executable))
        args = [\(command.arguments.map(tomlString).joined(separator: ", "))]
        """
    }

    /// Whether a line opens the server's table or one of its subtables, such as `.env`.
    private static func opensServerTable(_ line: Substring) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), !trimmed.hasPrefix("[[") else { return false }
        let header = trimmed.dropFirst().prefix { $0 != "]" }.replacingOccurrences(of: " ", with: "")
        let name = MCPClient.serverName
        return ["mcp_servers.\(name)", "mcp_servers.\"\(name)\"", "mcp_servers.'\(name)'"].contains { prefix in
            header == prefix || header.hasPrefix(prefix + ".")
        }
    }

    /// Removes the server's tables and, for a connect, appends the new one. Other lines keep their text.
    ///
    /// Blank and comment lines at the end of the server's table usually introduce the next table
    /// (`# Production DB` above `[mcp_servers.db]`), so they're held back and kept when another
    /// table follows. Comments followed by more of the server's keys are the server's, and go.
    static func settingTOML(_ text: String?, entry: String?) -> String {
        let lines = (text ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        var kept: [Substring] = []
        var held: [Substring] = []
        var skipping = false
        func isBlank(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") {
                let opensServer = opensServerTable(line)
                if skipping, !opensServer {
                    // Keep the lines that lead into this table, without doubling a blank line.
                    var lead = held[...]
                    if kept.last.map(isBlank) ?? true { lead = lead.drop(while: isBlank) }
                    kept += lead
                }
                held = []
                skipping = opensServer
            }
            if skipping {
                if trimmed.isEmpty || trimmed.hasPrefix("#") { held.append(line) } else { held = [] }
            } else {
                kept.append(line)
            }
        }
        var result = kept.joined(separator: "\n")
        while result.hasSuffix("\n\n") { result.removeLast() }
        if let entry {
            if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
            if !result.isEmpty { result += "\n" }
            result += entry + "\n"
        } else if !result.isEmpty && !result.hasSuffix("\n") {
            result += "\n"
        }
        return result
    }

    /// The entry as it reads in the client's file, for previews and for pasting by hand.
    static func entryText(_ client: MCPClient, command: MCPServerCommand) -> String {
        switch client.format {
        case .json(_, let type):
            let wrapped = OrderedJSON.object([.init(key: MCPClient.serverName, rawKey: OrderedJSON.stringToken(MCPClient.serverName),
                                                    value: jsonEntry(command, type: type))])
            return wrapped.serialized()
        case .codexTOML:
            return tomlEntry(command)
        }
    }

    private func backUp(_ text: String, client: MCPClient, extension ext: String) throws {
        let folder = backups.appending(path: client.id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let name = "\(stamp)-\(UUID().uuidString.prefix(8))" + (ext.isEmpty ? "" : ".\(ext)")
        let target = folder.appending(path: name)
        // Created owner-only from the start: settings files can hold API keys in `env`.
        guard FileManager.default.createFile(atPath: target.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw AtlasError("Atlas couldn’t back up \(client.name)’s settings, so it left them alone.")
        }
        let old = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .dropFirst(Self.keptBackups)
        for file in old { try? FileManager.default.removeItem(at: file) }
    }
}

extension OrderedJSON {
    /// The decoded strings of an array member, or nil when it is missing or holds anything else.
    func strings(_ key: String) -> [String]? {
        guard case .array(let items)? = self[key] else { return nil }
        var result: [String] = []
        for item in items {
            guard case .scalar(let raw) = item, raw.hasPrefix("\""), let text = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else { return nil }
            result.append(text)
        }
        return result
    }

    /// Sets any value at `path`, the way assigning a property does in JavaScript: an existing member
    /// keeps its place, a new one goes last, nil removes it.
    mutating func setValue(_ value: OrderedJSON?, forKey key: String, at path: [String], onlyIfMissing: Bool = false) {
        guard case .object(var members) = self else { return }
        if let first = path.first {
            guard let index = members.firstIndex(where: { $0.key == first }) else { return }
            members[index].value.setValue(value, forKey: key, at: Array(path.dropFirst()), onlyIfMissing: onlyIfMissing)
        } else if let index = members.firstIndex(where: { $0.key == key }) {
            if onlyIfMissing { return }
            if let value { members[index].value = value } else { members.remove(at: index) }
        } else if let value {
            members.append(Member(key: key, rawKey: Self.stringToken(key), value: value))
        }
        self = .object(members)
    }
}

extension Library {
    private func mcpConnections(_ shellValues: [String: String]) -> MCPConnections {
        MCPConnections(home: discovery.home, environment: discovery.environment,
                       backups: stateDirectory.appending(path: "Backups/MCP", directoryHint: .isDirectory),
                       shellValues: shellValues)
    }

    /// Whether each supported agent's settings start `command` as the `skills-atlas` server.
    /// `shellValues` are folder variables from the login shell (`ShellEnvironment.values()`); they
    /// override this process's environment when locating settings files.
    public func mcpStatuses(command: MCPServerCommand, shellValues: [String: String] = [:]) -> [MCPClientStatus] {
        let connections = mcpConnections(shellValues)
        return MCPClient.all.map { connections.status(of: $0, command: command) }
    }

    /// Changes whenever any agent's settings file does. Cheap enough to poll.
    public func mcpSettingsSignature(shellValues: [String: String] = [:]) -> String {
        mcpConnections(shellValues).signature()
    }

    /// What connecting or disconnecting would change, without changing anything.
    public func previewMCPChange(
        _ action: MCPConfigChange.Action, client: MCPClient, command: MCPServerCommand,
        shellValues: [String: String] = [:], processes: RunningAgents = .none
    ) throws -> MCPConfigChange {
        var change = try mcpConnections(shellValues).preview(action, client, command: command)
        change.agentIsRunning = processes.running(among: [client]).contains(client.agent)
        return change
    }

    /// Adds or replaces the `skills-atlas` entry in the agent's settings, after a backup.
    public func connectMCP(_ client: MCPClient, command: MCPServerCommand, shellValues: [String: String] = [:]) throws {
        try mcpConnections(shellValues).apply(.connect, client, command: command)
    }

    /// Removes the `skills-atlas` entry, after a backup. Nothing else in the file changes.
    public func disconnectMCP(_ client: MCPClient, shellValues: [String: String] = [:]) throws {
        try mcpConnections(shellValues).apply(.disconnect, client, command: MCPServerCommand(executable: ""))
    }

    /// The entry to paste into an agent Atlas doesn't configure itself: the common `mcpServers` form.
    public nonisolated static func mcpSnippet(command: MCPServerCommand) -> String {
        let client = MCPClient(agent: .claude, file: .home(""), format: .json(key: "mcpServers", type: nil))
        let entry = MCPConnections.entryText(client, command: command)
        return "{\n  \"mcpServers\": " + entry.replacingOccurrences(of: "\n", with: "\n  ") + "\n}"
    }
}
