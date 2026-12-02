import Foundation
import Testing
@testable import AtlasCore

struct AgentLoadCheckTests {
    @Test(arguments: [
        ("", SkillInvocation.anyone),
        ("disable-model-invocation: true\n", .personOnly),
        ("user-invocable: false\n", .agentOnly),
        ("disable-model-invocation: true\nuser-invocable: false\n", .nobody),
        ("disable-model-invocation: \"true\"\n", .personOnly),
        ("disable-model-invocation: false\nuser-invocable: true\n", .anyone),
        ("disable-model-invocation: sometimes\n", .anyone),
    ])
    func readsWhoCanStartASkill(settings: String, expected: SkillInvocation) throws {
        let manifest = try SkillManifest.read(Data("---\nname: a\ndescription: b\n\(settings)---\nGo.\n".utf8), fallback: "a")
        #expect(manifest.invocation == expected)
    }

    @Test func startsClaudeWithoutHooksServersOrAPrompt() throws {
        let arguments = AgentLoadQuestion.arguments(.claude)
        #expect(arguments.contains(#"{"disableAllHooks":true}"#))
        #expect(arguments.contains("--strict-mcp-config"))
        #expect(arguments.contains("--no-session-persistence"))
        let sources = try #require(arguments.firstIndex(of: "--setting-sources"))
        #expect(arguments[sources + 1] == "user")
        let sent = AgentLoadQuestion.messages(.claude, folder: URL(fileURLWithPath: "/tmp"))
        #expect(sent.count == 1)
        #expect(sent.first?["type"] as? String == "control_request")
    }

    private func report(_ agent: Agent, _ json: String) throws -> AgentLoadReport {
        try #require(try AgentLoadQuestion.report(agent, line: Data(json.utf8), at: Date()))
    }

    private let claudeAnswer = #"{"type":"control_response","response":{"response":{"commands":[{"name":"demo"},{"name":"docx","aliases":["anthropic-skills:docx"]},{"name":"anthropic-skills:computer-use"},{"name":"plug:tool"},{"name":"code-review","builtin":true}]}}}"#

    @Test func claudeNamesWhatItLoadedAndNotItsOwnCommands() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".claude/skills/folder", name: "demo")
        try home.makeSkill(at: ".claude/skills/synced/a_b/docx", name: "docx")
        try home.makeSkill(at: ".claude/skills/synced/a_b/computer-use", name: "computer-use")
        try home.makeSkill(at: ".claude/skills/code-review", name: "code-review")
        try home.makeSkill(at: ".claude/skills/gone", name: "gone")
        try home.write("---\nname: quiet\ndescription: Q.\nuser-invocable: false\n---\nGo.\n", to: home.home.appending(path: ".claude/skills/quiet/SKILL.md"))
        try home.makeSkill(at: ".claude/skills/offed", name: "offed")
        var report = try report(.claude, claudeAnswer)
        report.overrides = ["offed": "off"]
        let skills = await home.library.scan().skills
        func state(_ name: String) throws -> AgentLoadState? { report.state(of: try #require(skills.first { $0.manifest.name == name })) }
        #expect(try state("demo") == .loaded)
        #expect(try state("docx") == .loaded)
        #expect(try state("computer-use") == .loaded)
        #expect(try state("code-review") == .missing)
        #expect(try state("gone") == .missing)
        #expect(try state("quiet") == .notListed)
        #expect(try state("offed") == .off)
    }

    @Test func codexMatchesFilesThroughLinks() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let real = try home.makeSkill(at: ".agents/skills/demo", name: "demo")
        let link = home.home.appending(path: ".codex/skills/demo")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let off = try home.makeSkill(at: ".agents/skills/off", name: "off")
        let bad = try home.makeSkill(at: ".agents/skills/bad", name: "bad")
        try home.makeSkill(at: ".agents/skills/gone", name: "gone")
        try home.makeSkill(at: ".claude/skills/other", name: "other")
        let answer: [String: Any] = ["id": 1, "result": ["data": [[
            "skills": [["name": "demo", "path": link.appending(path: "SKILL.md").path, "enabled": true],
                       ["name": "off", "path": off.appending(path: "SKILL.md").path, "enabled": false]],
            "errors": [["path": bad.appending(path: "SKILL.md").path, "message": "missing field"]],
        ]]]]
        let line = try JSONSerialization.data(withJSONObject: answer)
        let report = try #require(try AgentLoadQuestion.report(.codex, line: line, at: Date()))
        let skills = await home.library.scan().skills
        func state(_ name: String) throws -> AgentLoadState? { report.state(of: try #require(skills.first { $0.manifest.name == name })) }
        #expect(try state("demo") == .loaded)
        #expect(try state("off") == .off)
        #expect(try state("bad") == .failed("missing field"))
        #expect(try state("gone") == .missing)
        // Codex doesn't read ~/.claude/skills, so it has nothing to say.
        #expect(try state("other") == nil)
    }

    @Test func anAnswerFromBeforeAnInstallSaysNothing() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        try home.makeSkill(at: ".claude/skills/demo", name: "demo")
        let skill = try #require(await home.library.scan().skills.first)
        let old = try #require(try AgentLoadQuestion.report(.claude, line: Data(claudeAnswer.utf8), at: Date(timeIntervalSinceNow: -3600)))
        #expect(old.state(of: skill) == nil)
    }

    @Test func anAnswerWithoutAListIsAnError() {
        #expect(throws: AtlasError.self) {
            _ = try AgentLoadQuestion.report(.claude, line: Data(#"{"type":"control_response","response":{"subtype":"error"}}"#.utf8), at: Date())
        }
        #expect(throws: AtlasError.self) {
            _ = try AgentLoadQuestion.report(.codex, line: Data(#"{"id":1,"error":{"message":"no such method"}}"#.utf8), at: Date())
        }
    }

    // MARK: The process

    private func script(_ body: String) throws -> (URL, URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ask-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "claude")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return (file, folder)
    }

    private func exchange(_ body: String, timeout: Duration = .seconds(10)) async throws -> String {
        let (file, folder) = try script(body)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await ProcessRunner.exchange(file, arguments: [], environment: ["PATH": "/usr/bin:/bin"], input: Data("hello\n".utf8),
                                                directory: folder, timeout: timeout) { line in
            let text = String(decoding: line, as: UTF8.self)
            return text.hasPrefix("answer ") ? text : nil
        }
    }

    @Test func readsAnAnswerFromAToolThatKeepsRunning() async throws {
        let started = Date()
        let answer = try await exchange("read line; echo noise; printf 'answer '; echo $line; cat >/dev/null; sleep 30")
        #expect(answer == "answer hello")
        // Well under the tool's 30 seconds, with room for a busy CI runner.
        #expect(Date().timeIntervalSince(started) < 20)
    }

    @Test func stopsAToolThatNeverAnswers() async throws {
        await #expect(throws: AtlasError.self) { _ = try await exchange("sleep 30", timeout: .milliseconds(300)) }
    }

    @Test func reportsAToolThatQuits() async throws {
        await #expect(throws: AtlasError.self) { _ = try await exchange("exit 1") }
    }

    /// Asks the real agents on this Mac: `ATLAS_ASK_AGENTS=1 ./scripts/test.sh --filter asksTheRealAgents`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_ASK_AGENTS"] != nil))
    func asksTheRealAgents() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "ask-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        let library = Library(stateDirectory: state)
        let skills = await library.scan().skills
        for agent in await library.askableAgents() {
            let started = Date()
            let report = try await library.askLoadedSkills(agent)
            let states = skills.compactMap { skill in report.state(of: skill).map { (skill.manifest.name, $0) } }
            let counts = Dictionary(grouping: states, by: { "\($0.1)" }).mapValues(\.count)
            print("ASK \(agent.name) \(Date().timeIntervalSince(started)) \(counts) notLoaded=\(states.filter { $0.1 != .loaded }.map(\.0))")
            #expect(!states.isEmpty)
        }
    }
}
