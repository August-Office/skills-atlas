import Foundation
import Testing
@testable import AtlasCore

struct MCPConnectionTests {
    private let command = MCPServerCommand(executable: "/Applications/Skills Atlas.app/Contents/MacOS/atlas")
    private func client(_ agent: Agent) throws -> MCPClient { try #require(MCPClient.all.first { $0.agent == agent }) }
    private func status(_ home: TestHome, _ agent: Agent, _ command: MCPServerCommand? = nil) async throws -> MCPClientStatus {
        try #require(await home.library.mcpStatuses(command: command ?? self.command).first { $0.client.agent == agent })
    }

    @Test func claudeEntryKeepsTheRestOfTheFileInOrder() async throws {
        let home = try TestHome()
        let original = """
            {
              "numStartups": 12,
              "projects": {
                "/p": {
                  "allowedTools": []
                }
              },
              "zeta": "last"
            }

            """
        try home.write(original, to: home.home.appending(path: ".claude.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: home.home.appending(path: ".claude.json").path)
        #expect(try await status(home, .claude).state == .notConnected)

        let preview = try await home.library.previewMCPChange(.connect, client: client(.claude), command: command)
        #expect(!preview.createsFile && preview.entry.contains("\"type\": \"stdio\""))
        try await home.library.connectMCP(client(.claude), command: command)

        let text = try String(contentsOf: home.home.appending(path: ".claude.json"), encoding: .utf8)
        #expect(text.hasPrefix(String(original.dropLast(3))))  // every existing member, in order
        #expect(text.contains("\"mcpServers\": {\n    \"skills-atlas\": {\n      \"type\": \"stdio\",\n      \"command\": \"/Applications/Skills Atlas.app/Contents/MacOS/atlas\""))
        #expect(text.hasSuffix("}\n"))
        let permissions = try FileManager.default.attributesOfItem(atPath: home.home.appending(path: ".claude.json").path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        #expect(try await status(home, .claude).state == .connected)

        // A backup of the original, and connecting again changes nothing.
        let backups = try FileManager.default.contentsOfDirectory(atPath: home.home.appending(path: "atlas-state/Backups/MCP/claude").path)
        #expect(backups.count == 1)
        try await home.library.connectMCP(client(.claude), command: command)
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.home.appending(path: "atlas-state/Backups/MCP/claude").path).count == 1)

        // The app moved: the entry is ours but starts another copy.
        let moved = MCPServerCommand(executable: "/Users/me/Downloads/Skills Atlas.app/Contents/MacOS/atlas")
        #expect(try await status(home, .claude, moved).state == .otherCommand(command.executable + " mcp"))

        try await home.library.disconnectMCP(client(.claude))
        let after = try String(contentsOf: home.home.appending(path: ".claude.json"), encoding: .utf8)
        #expect(after.contains("\"mcpServers\": {}") && after.contains("\"zeta\": \"last\"") && !after.contains("skills-atlas"))
    }

    @Test func createsAMissingFileAndFollowsLinks() async throws {
        let home = try TestHome()
        let preview = try await home.library.previewMCPChange(.connect, client: client(.cursor), command: command)
        #expect(preview.createsFile)
        try await home.library.connectMCP(client(.cursor), command: command)
        let created = try String(contentsOf: home.home.appending(path: ".cursor/mcp.json"), encoding: .utf8)
        #expect(created == """
            {
              "mcpServers": {
                "skills-atlas": {
                  "command": "/Applications/Skills Atlas.app/Contents/MacOS/atlas",
                  "args": [
                    "mcp"
                  ]
                }
              }
            }

            """)

        // A dotfiles link stays a link; the target file changes.
        let target = home.home.appending(path: "dotfiles/settings.json")
        try home.write("{\"theme\": \"dark\"}", to: target)
        try FileManager.default.createDirectory(at: home.home.appending(path: ".gemini"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.home.appending(path: ".gemini/settings.json"), withDestinationURL: target)
        try await home.library.connectMCP(client(.gemini), command: command)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: home.home.appending(path: ".gemini/settings.json").path) == target.path)
        let linked = try String(contentsOf: target, encoding: .utf8)
        #expect(linked.contains("\"theme\": \"dark\"") && linked.contains("skills-atlas"))
    }

    @Test func refusesFilesItCantReadExactly() async throws {
        let home = try TestHome()
        let commented = "{\n  // my servers\n  \"mcpServers\": {}\n}\n"
        try home.write(commented, to: home.home.appending(path: ".gemini/settings.json"))
        guard case .unreadable = try await status(home, .gemini).state else {
            Issue.record("A file with comments should be unreadable")
            return
        }
        await #expect(throws: (any Error).self) { try await home.library.connectMCP(try client(.gemini), command: command) }
        #expect(try String(contentsOf: home.home.appending(path: ".gemini/settings.json"), encoding: .utf8) == commented)

        // An mcpServers value that isn't an object can't take the entry; the file is left alone.
        try home.write("{\"mcpServers\": null}", to: home.home.appending(path: ".cursor/mcp.json"))
        await #expect(throws: (any Error).self) { try await home.library.connectMCP(try client(.cursor), command: command) }
        #expect(try String(contentsOf: home.home.appending(path: ".cursor/mcp.json"), encoding: .utf8) == "{\"mcpServers\": null}")
    }

    @Test func codexTableIsAddedReplacedAndRemoved() async throws {
        let home = try TestHome()
        let config = home.home.appending(path: ".codex/config.toml")
        let original = """
            model = "gpt-5"

            [mcp_servers.other]
            command = "npx"
            args = ["-y", "other"]

            [mcp_servers.skills-atlas]
            command = "/old/atlas"
            args = ["mcp"]

            [mcp_servers.skills-atlas.env]
            A = "1"

            [features]
            plugins = true
            """
        try home.write(original, to: config)
        #expect(try await status(home, .codex).state == .otherCommand("/old/atlas mcp"))

        try await home.library.connectMCP(client(.codex), command: command)
        let text = try String(contentsOf: config, encoding: .utf8)
        #expect(text == """
            model = "gpt-5"

            [mcp_servers.other]
            command = "npx"
            args = ["-y", "other"]

            [features]
            plugins = true

            [mcp_servers.skills-atlas]
            command = "/Applications/Skills Atlas.app/Contents/MacOS/atlas"
            args = ["mcp"]

            """)
        #expect(try await status(home, .codex).state == .connected)

        try await home.library.disconnectMCP(client(.codex))
        let removed = try String(contentsOf: config, encoding: .utf8)
        #expect(removed == """
            model = "gpt-5"

            [mcp_servers.other]
            command = "npx"
            args = ["-y", "other"]

            [features]
            plugins = true

            """)
        #expect(try await status(home, .codex).state == .notConnected)
    }

    @Test func aDisconnectThatWouldBreakTheFileChangesNothing() async throws {
        let home = try TestHome()
        let config = home.home.appending(path: ".codex/config.toml")
        // A line inside a multi-line array starts with "[", which a line-based edit can mistake
        // for a table header. The result wouldn't parse, so it must never be written.
        let original = """
            [mcp_servers.skills-atlas]
            command = "/x/atlas"
            args = ["mcp"]
            matrix = [
            [1],
            ]

            """
        try home.write(original, to: config)
        #expect(try await status(home, .codex).state == .otherCommand("/x/atlas mcp"))
        await #expect(throws: (any Error).self) { try await home.library.disconnectMCP(try client(.codex)) }
        #expect(try String(contentsOf: config, encoding: .utf8) == original)
    }

    @Test func backupsAreOwnerOnly() async throws {
        let home = try TestHome()
        try home.write("{\"env\": {\"API_KEY\": \"x\"}}", to: home.home.appending(path: ".cursor/mcp.json"))
        try await home.library.connectMCP(client(.cursor), command: command)
        let folder = home.home.appending(path: "atlas-state/Backups/MCP/cursor")
        let backup = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path).first)
        let permissions = try FileManager.default.attributesOfItem(atPath: folder.appending(path: backup).path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }

    @Test func disconnectKeepsCommentsThatIntroduceTheNextTable() async throws {
        let home = try TestHome()
        let config = home.home.appending(path: ".codex/config.toml")
        try home.write("""
            model = "gpt-5"

            [mcp_servers.skills-atlas]
            # Added by Skills Atlas
            command = "/A/atlas"
            args = ["mcp"]

            # Production DB – do not remove
            [mcp_servers.db]
            command = "db"

            """, to: config)
        try await home.library.disconnectMCP(client(.codex))
        #expect(try String(contentsOf: config, encoding: .utf8) == """
            model = "gpt-5"

            # Production DB – do not remove
            [mcp_servers.db]
            command = "db"

            """)
    }

    @Test func writesNeverWidenPermissionsAndLeaveNoTemporaryFile() async throws {
        let home = try TestHome()
        let cursor = home.home.appending(path: ".cursor/mcp.json")
        try home.write("{}", to: cursor)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: cursor.path)
        try await home.library.connectMCP(client(.cursor), command: command)
        #expect(try FileManager.default.attributesOfItem(atPath: cursor.path)[.posixPermissions] as? Int == 0o640)
        #expect(try FileManager.default.contentsOfDirectory(atPath: cursor.deletingLastPathComponent().path) == ["mcp.json"])

        // A new file is owner-only.
        try await home.library.connectMCP(client(.devin), command: command)
        let windsurf = home.home.appending(path: ".codeium/windsurf/mcp_config.json")
        #expect(try FileManager.default.attributesOfItem(atPath: windsurf.path)[.posixPermissions] as? Int == 0o600)

        // When the folder can't take the temporary file, the original is untouched and nothing is left behind.
        let gemini = home.home.appending(path: ".gemini/settings.json")
        try home.write("{\"theme\": \"dark\"}", to: gemini)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: gemini.deletingLastPathComponent().path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: gemini.deletingLastPathComponent().path) }
        await #expect(throws: (any Error).self) { try await home.library.connectMCP(try client(.gemini), command: command) }
        #expect(try String(contentsOf: gemini, encoding: .utf8) == "{\"theme\": \"dark\"}")
        #expect(try FileManager.default.contentsOfDirectory(atPath: gemini.deletingLastPathComponent().path) == ["settings.json"])
    }

    @Test func codexHomeAndQuotingAreRespected() async throws {
        let home = try TestHome()
        let codexHome = home.home.appending(path: "custom-codex")
        let library = Library(home: home.home, stateDirectory: home.home.appending(path: "state"), environment: ["CODEX_HOME": codexHome.path])
        let odd = MCPServerCommand(executable: "/Apps/My \"Atlas\"\\copy/atlas")
        try await library.connectMCP(client(.codex), command: odd)
        let text = try String(contentsOf: codexHome.appending(path: "config.toml"), encoding: .utf8)
        #expect(text.contains(#"command = "/Apps/My \"Atlas\"\\copy/atlas""#))
        #expect(try #require(await library.mcpStatuses(command: odd).first { $0.client.agent == .codex }).state == .connected)
    }

    @Test func snippetIsValidJSON() throws {
        let snippet = Library.mcpSnippet(command: command)
        let object = try #require(JSONSerialization.jsonObject(with: Data(snippet.utf8)) as? [String: Any])
        let entry = try #require((object["mcpServers"] as? [String: Any])?["skills-atlas"] as? [String: Any])
        #expect(entry["command"] as? String == command.executable && entry["args"] as? [String] == ["mcp"])
    }

    @Test func checkWorkflowIsWrittenOnce() throws {
        let home = try TestHome()
        let project = home.home.appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let workflow = CheckWorkflow(version: "0.2.0", failOn: "warning")
        #expect(workflow.text.contains("uses: August-Office/skills-atlas@v0.2.0"))
        #expect(workflow.text.contains("fail-on: warning") && workflow.text.contains("runs-on: macos-15"))
        let url = try workflow.write(to: project)
        #expect(url.path.hasSuffix(".github/workflows/skills-atlas-check.yml"))
        #expect(throws: (any Error).self) { try workflow.write(to: project) }

        let linked = home.home.appending(path: "linked")
        try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked.appending(path: ".github"), withDestinationURL: home.home.appending(path: "elsewhere"))
        #expect(throws: (any Error).self) { try workflow.write(to: linked) }
    }
}
