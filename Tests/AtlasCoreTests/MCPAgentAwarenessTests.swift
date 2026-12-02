import Foundation
import Testing
@testable import AtlasCore

struct ShellEnvironmentTests {
    private let marker = "ATLAS-ENV-test"

    private func output(_ fields: [String], noise: String = "") -> Data {
        var data = Data(noise.utf8)
        for field in fields { data.append(Data(field.utf8)); data.append(0) }
        data.append(Data("prompt% ".utf8))
        return data
    }

    @Test func readsFieldsBetweenMarkersOnly() {
        let data = output([marker, "/c", "", "/g", "/x", marker], noise: "Welcome!\nlast login\n")
        #expect(ShellEnvironment.parse(data, marker: marker) == [
            "CLAUDE_CONFIG_DIR": "/c", "GEMINI_CLI_HOME": "/g", "XDG_CONFIG_HOME": "/x"
        ])
        // A missing closing marker, a wrong count or no marker at all yields nothing.
        #expect(ShellEnvironment.parse(output([marker, "/c", "/o", "/g", "/x"]), marker: marker).isEmpty)
        #expect(ShellEnvironment.parse(output([marker, "/c", "/o", "/g", marker]), marker: marker).isEmpty)
        #expect(ShellEnvironment.parse(Data("zsh: no job control".utf8), marker: marker).isEmpty)
    }

    @Test func keepsOnlyAbsolutePathsToExistingFolders() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "atlas-shell-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "file")
        try Data().write(to: file)
        let accepted = ShellEnvironment.accepted([
            "CLAUDE_CONFIG_DIR": folder.path,
            "CODEX_HOME": "relative/codex",
            "GEMINI_CLI_HOME": file.path
        ])
        #expect(accepted == ["CLAUDE_CONFIG_DIR": folder.path])
        #expect(ShellEnvironment.accepted(["CODEX_HOME": "/missing-\(UUID().uuidString)"]).isEmpty)
        #expect(ShellEnvironment.accepted(["CODEX_HOME": folder.path + "\n/etc"]).isEmpty)
    }

    @Test func scriptQuotesEveryVariable() {
        let script = ShellEnvironment.script(marker: marker)
        #expect(script == "/usr/bin/printf '%s\\0' '\(marker)' \"$CLAUDE_CONFIG_DIR\" \"$CODEX_HOME\" \"$GEMINI_CLI_HOME\" \"$XDG_CONFIG_HOME\" '\(marker)'")
    }

    @Test func runsOnlyListedShells() {
        let shell = ShellEnvironment.loginShell(allowed: ["/bin/zsh", "/bin/bash", "/bin/sh", "/opt/homebrew/bin/fish"])
        #expect(shell == nil || shell!.hasPrefix("/"))
        #expect(ShellEnvironment.loginShell(allowed: []) == nil)
    }

    @Test func shellValuesLocateSettingsFilesAndAreLabelled() async throws {
        let home = try TestHome()
        let codex = home.home.appending(path: "elsewhere/codex")
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        let command = MCPServerCommand(executable: "/A/atlas")
        let codexClient = try #require(MCPClient.all.first { $0.agent == .codex })
        try await home.library.connectMCP(codexClient, command: command, shellValues: ["CODEX_HOME": codex.path])
        #expect(FileManager.default.fileExists(atPath: codex.appending(path: "config.toml").path))
        #expect(!FileManager.default.fileExists(atPath: home.home.appending(path: ".codex/config.toml").path))
        let status = try #require(await home.library.mcpStatuses(command: command, shellValues: ["CODEX_HOME": codex.path])
            .first { $0.client.agent == .codex })
        #expect(status.state == .connected && status.variableFromShell == "CODEX_HOME")
        let claude = try #require(await home.library.mcpStatuses(command: command, shellValues: ["CODEX_HOME": codex.path])
            .first { $0.client.agent == .claude })
        #expect(claude.variableFromShell == nil)
    }
}

struct RunningAgentsTests {
    private func running(_ processes: [RunningProcess]) -> Set<Agent> {
        RunningAgents { processes }.running()
    }

    @Test func recognisesEachAgent() {
        #expect(running([RunningProcess(path: "/Users/me/.local/share/claude/versions/2.1.3", arguments: ["claude"])]) == [.claude])
        #expect(running([RunningProcess(path: "/opt/homebrew/bin/node", arguments: ["node", "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js"])]) == [.claude])
        #expect(running([RunningProcess(path: "/opt/homebrew/bin/codex", arguments: ["codex"])]) == [.codex])
        #expect(running([RunningProcess(path: "/usr/local/bin/node", arguments: ["node", "/usr/local/lib/node_modules/@google/gemini-cli/dist/index.js"])]) == [.gemini])
        #expect(running([RunningProcess(path: "/Applications/Cursor.app/Contents/MacOS/Cursor", arguments: [])]) == [.cursor])
        #expect(running([RunningProcess(path: "/Applications/Grok Build.app/Contents/MacOS/Grok Build", arguments: [])]) == [.cursor])
        #expect(running([RunningProcess(path: "/Applications/Devin.app/Contents/MacOS/Devin", arguments: [])]) == [.devin])
        #expect(running([RunningProcess(path: "/Applications/Windsurf.app/Contents/MacOS/Electron", arguments: [])]) == [.devin])
        #expect(running([RunningProcess(path: "/Users/me/.local/bin/devin", arguments: ["devin"])]) == [.devin])
    }

    @Test func ignoresLookalikes() {
        #expect(running([
            RunningProcess(path: "/System/Library/PrivateFrameworks/TextInputUIMacHelper.framework/Versions/A/XPCServices/CursorUIViewService.xpc/Contents/MacOS/CursorUIViewService", arguments: []),
            RunningProcess(path: "/opt/homebrew/bin/node", arguments: ["node", "server.js", "--name", "claude"]),
            RunningProcess(path: "/usr/bin/vim", arguments: ["vim", "/Users/me/.codex/config.toml"]),
            RunningProcess(path: "/Applications/Claude.app/Contents/MacOS/Claude", arguments: [])
        ]).isEmpty)
    }

    @Test func parsesProcArgs() {
        // argc, the executable path padded with NULs, then each argument and the environment.
        // Built one typed field at a time: a single chain of `+` on untyped literals is too much
        // for the type checker on CI's compiler.
        func field(_ text: String, padding: Int = 1) -> [UInt8] {
            Array(text.utf8) + [UInt8](repeating: 0, count: padding)
        }
        var bytes: [UInt8] = withUnsafeBytes(of: Int32(3)) { Array($0) }
        bytes += field("/opt/homebrew/bin/node", padding: 3)
        for argument in ["node", "cli.js", "--x", "PATH=/usr/bin"] {
            bytes += field(argument)
        }
        #expect(SystemProcesses.parseProcArgs(bytes) == ["node", "cli.js", "--x"])
        #expect(SystemProcesses.parseProcArgs([1, 0]).isEmpty)
    }

    @Test func listsThisMacsProcesses() {
        // The test runner itself is one of this user's processes.
        #expect(!SystemProcesses.list().isEmpty)
    }

    @Test func previewWarnsWhenTheAgentRuns() async throws {
        let home = try TestHome()
        let claude = try #require(MCPClient.all.first { $0.agent == .claude })
        let running = RunningAgents { [RunningProcess(path: "/x/claude", arguments: ["claude"])] }
        let change = try await home.library.previewMCPChange(.connect, client: claude, command: MCPServerCommand(executable: "/A/atlas"), processes: running)
        #expect(change.agentIsRunning)
        let quiet = try await home.library.previewMCPChange(.connect, client: claude, command: MCPServerCommand(executable: "/A/atlas"))
        #expect(!quiet.agentIsRunning)
    }
}

struct ConnectionMemoryTests {
    private let command = MCPServerCommand(executable: "/A/atlas")

    @Test func anEntryThatDisappearsReadsAsRemoved() async throws {
        let home = try TestHome()
        let claude = try #require(MCPClient.all.first { $0.agent == .claude })
        var memory = MCPConnectionMemory()
        func status() async throws -> MCPClientStatus {
            try #require(await home.library.mcpStatuses(command: command).first { $0.client.agent == .claude })
        }
        // Never connected: not removed.
        #expect(!memory.wasRemoved(try await status()))

        try await home.library.connectMCP(claude, command: command)
        memory.remember(try await status())
        #expect(memory.keys.count == 1)

        // Claude Code saves its state from memory, without the entry.
        try home.write("{\n  \"numStartups\": 4\n}\n", to: home.home.appending(path: ".claude.json"))
        let gone = try await status()
        #expect(gone.state == .notConnected && memory.wasRemoved(gone))

        // Disconnecting on purpose forgets it.
        memory.forget(gone)
        #expect(!memory.wasRemoved(gone))
    }

    @Test func onlyTheOptionsDifferingReadsAsReconnectToApply() async throws {
        let home = try TestHome()
        let cursor = try #require(MCPClient.all.first { $0.agent == .cursor })
        try await home.library.connectMCP(cursor, command: command)
        let locked = MCPServerCommand(executable: "/A/atlas", arguments: ["mcp", "--no-file-contents"])
        let status = try #require(await home.library.mcpStatuses(command: locked).first { $0.client.agent == .cursor })
        #expect(status.state == .otherOptions("/A/atlas mcp"))

        let moved = MCPServerCommand(executable: "/B/atlas", arguments: ["mcp", "--no-file-contents"])
        let elsewhere = try #require(await home.library.mcpStatuses(command: moved).first { $0.client.agent == .cursor })
        #expect(elsewhere.state == .otherCommand("/A/atlas mcp"))
    }

    @Test func aHandMadeEntryThatDisappearsIsJustNotConnected() async throws {
        let home = try TestHome()
        let memory = MCPConnectionMemory()
        // The person added the entry themselves; Atlas saw it but never wrote it.
        try home.write("{\n  \"mcpServers\": {\n    \"skills-atlas\": {\"command\": \"/A/atlas\", \"args\": [\"mcp\"]}\n  }\n}\n",
                       to: home.home.appending(path: ".claude.json"))
        let seen = try #require(await home.library.mcpStatuses(command: command).first { $0.client.agent == .claude })
        #expect(seen.state == .connected)
        try home.write("{}\n", to: home.home.appending(path: ".claude.json"))
        let gone = try #require(await home.library.mcpStatuses(command: command).first { $0.client.agent == .claude })
        #expect(gone.state == .notConnected && !memory.wasRemoved(gone))
    }

    @Test func signatureChangesWithTheFile() async throws {
        let home = try TestHome()
        let before = await home.library.mcpSettingsSignature()
        try home.write("{}", to: home.home.appending(path: ".cursor/mcp.json"))
        let after = await home.library.mcpSettingsSignature()
        #expect(before != after)
        #expect(await home.library.mcpSettingsSignature() == after)
    }
}
