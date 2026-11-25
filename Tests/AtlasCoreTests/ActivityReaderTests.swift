import Foundation
import SQLite3
import Testing
@testable import AtlasCore

/// Fixtures follow the shapes in docs/research/activity-and-discovery.md.
struct ActivityReaderTests {
    @Test func claudeReadsToolCallsSlashCommandsAndSubagents() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let transcript = """
            {"type":"assistant","timestamp":"2026-11-20T16:08:27.590Z","sessionId":"s1","cwd":"/Users/me/Projects/app","message":{"model":"claude-opus-5-5","content":[{"type":"tool_use","id":"toolu_1","name":"Skill","input":{"skill":"verify","args":"secret prompt words"}}]}}
            {"type":"user","timestamp":"2026-11-20T16:08:27.674Z","sessionId":"s1","cwd":"/Users/me/Projects/app","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1","content":"Launching skill: verify"}]},"toolUseResult":{"success":true,"commandName":"verify"}}
            {"type":"user","isMeta":true,"sourceToolUseID":"toolu_1","timestamp":"2026-11-20T16:08:27.673Z","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /Users/me/.claude/skills/verify\\n\\n# Verify\\nsecret prompt words"}]}}
            {"type":"assistant","timestamp":"2026-11-20T16:09:00.000Z","sessionId":"s1","message":{"model":"claude-opus-5-5","content":[{"type":"tool_use","id":"toolu_2","name":"Skill","input":{"skill":"verify"}}]}}
            {"type":"user","timestamp":"2026-11-20T16:09:01.000Z","sessionId":"s1","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_2","is_error":true,"content":"Unknown skill"}]}}
            {"type":"user","promptId":"p1","timestamp":"2026-11-24T12:22:08.352Z","cwd":"/Users/me/Projects/app","sessionId":"s1","message":{"role":"user","content":"<command-message>interface-details</command-message>\\n<command-name>/interface-details</command-name>\\n<command-args>secret prompt words</command-args>"}}
            {"type":"user","isMeta":true,"promptId":"p1","timestamp":"2026-11-24T12:22:08.400Z","message":{"role":"user","content":[{"type":"text","text":"Base directory for this skill: /Users/me/.claude/skills/interface-details\\n\\n# Body"}]}}
            {"type":"assistant","timestamp":"2026-11-24T12:22:10.000Z","message":{"model":"claude-sonnet-5-5","content":[{"type":"text","text":"ok"}]}}
            {"type":"user","promptId":"p2","timestamp":"2026-11-24T12:30:00.000Z","sessionId":"s1","message":{"role":"user","content":"<command-name>/clear</command-name>"}}
            {"type":"assistant","timestamp":"2026-11-24T12:30:01.000Z","message":{"model":"claude-sonnet-5-5","content":[]}}
            """
        try fixture.write(transcript, to: ".claude/projects/-Users-me-Projects-app/s1.jsonl")
        let subagent = """
            {"type":"assistant","timestamp":"2026-11-21T09:00:00Z","sessionId":"s1","cwd":"/Users/me/Projects/app","isSidechain":true,"message":{"model":"claude-haiku-5-5","content":[{"type":"tool_use","id":"toolu_sub","name":"Skill","input":{"skill":"plugin:review"}}]}}
            {"type":"user","isMeta":true,"sourceToolUseID":"toolu_sub","message":{"content":[{"type":"text","text":"Base directory for this skill: /Users/me/.claude/plugins/cache/m/review/skills/review"}]}}
            {"type":"user","timestamp":"2026-11-21T09:00:01Z","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_sub"}]}}
            """
        try fixture.write(subagent, to: ".claude/projects/-Users-me-Projects-app/s1/subagents/agent-a1.jsonl")

        let snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        let buckets = snapshot.buckets.sorted { $0.firstUsed < $1.firstUsed }
        #expect(buckets.count == 4)

        let verify = try #require(buckets.first { $0.key.skillName == "verify" && $0.successes == 1 })
        #expect(verify.key.skillPath == "/Users/me/.claude/skills/verify")
        #expect(verify.key.model == "claude-opus-5-5")
        #expect(verify.key.project == "/Users/me/Projects/app")
        #expect(verify.key.trigger == .model)
        #expect(verify.key.evidence == .observed)

        let failed = try #require(buckets.first { $0.key.skillName == "verify" && $0.failures == 1 })
        #expect(failed.successes == 0)

        let typed = try #require(buckets.first { $0.key.skillName == "interface-details" })
        #expect(typed.key.trigger == .user)
        #expect(typed.key.skillPath == "/Users/me/.claude/skills/interface-details")
        #expect(typed.key.model == "claude-sonnet-5-5")

        let plugin = try #require(buckets.first { $0.key.skillName == "plugin:review" })
        #expect(plugin.key.skillPath == "/Users/me/.claude/plugins/cache/m/review/skills/review")
        #expect(!buckets.contains { $0.key.skillName == "clear" })
        #expect(snapshot.coverage[.claude]?.files == 2)
    }

    @Test func claudeRereadsOnlyAppendedLinesAndKeepsPendingCalls() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let path = ".claude/projects/p/s.jsonl"
        try fixture.write("""
            {"type":"assistant","timestamp":"2026-04-01T10:00:00Z","message":{"model":"m","content":[{"type":"tool_use","id":"a","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"a"}]}}
            {"type":"assistant","timestamp":"2026-04-01T11:00:00Z","message":{"model":"m","content":[{"type":"tool_use","id":"b","name":"Skill","input":{"skill":"example"}}]}}

            """, to: path)
        var snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        #expect(snapshot.buckets.map(\.successes).reduce(0, +) == 1)

        snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        #expect(snapshot.coverage[.claude]?.filesRead == 0)

        try fixture.append("""
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"b"}]}}
            {"type":"assistant","timestamp":"2026-04-02T10:00:00Z","message":{"model":"m","content":[{"type":"tool_use","id":"c","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"c"}]}}

            """, to: path)
        snapshot = try await fixture.library.refreshActivity(agents: [.claude])
        #expect(snapshot.coverage[.claude]?.filesRead == 1)
        #expect(snapshot.buckets.map(\.successes).reduce(0, +) == 3)
    }

    @Test func incrementalReadStartsAtTheLastOffset() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let index = ActivityIndex(file: fixture.home.appending(path: "state/activity.json"))
        let root = fixture.home.appending(path: "logs")
        let file = "logs/s.jsonl"
        let line = #"{"type":"assistant","timestamp":"2026-04-01T10:00:00Z","message":{"model":"m","content":[{"type":"tool_use","id":"ID","name":"Skill","input":{"skill":"x"}}]}}"# + "\n"
            + #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"ID"}]}}"# + "\n"
        try fixture.write(line.replacingOccurrences(of: "ID", with: "one"), to: file)
        let location = ActivityLocation(agent: .claude, source: .claudeTranscripts, roots: [root])
        try await index.refresh([location])
        let firstOffset = try #require(await index.cursorOffset(fixture.home.appending(path: file).path))
        // Overwrite the already-read bytes with garbage of the same length; only appended data is read.
        var data = try Data(contentsOf: fixture.home.appending(path: file))
        data.replaceSubrange(0..<data.count, with: Data(repeating: 0x20, count: data.count))
        data.append(Data(line.replacingOccurrences(of: "ID", with: "two").utf8))
        try data.write(to: fixture.home.appending(path: file))
        let snapshot = try await index.refresh([location])
        #expect(snapshot.buckets.map(\.successes).reduce(0, +) == 2)
        #expect(try #require(await index.cursorOffset(fixture.home.appending(path: file).path)) > firstOffset)
        #expect(snapshot.coverage[.claude]?.malformedLines == 0)
    }

    @Test func skipsMalformedLinesAndOversizedFiles() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write("""
            {"type":"assistant","timestamp":"2026-04-01T10:00:00Z","message":{"model":"m","content":[{"type":"tool_use","id":"a","name":"Skill","input":{"skill":"example"}}]}}
            {"type":"user", this is not json "Skill" tool_use_id
            {"type":"mystery","newField":{"Skill":1}}
            {"type":"user","unknownField":[1,2],"message":{"content":[{"type":"tool_result","tool_use_id":"a"}]}}
            """, to: "logs/ok.jsonl")
        try fixture.write(String(repeating: "x", count: 2048), to: "logs/big.jsonl")
        let index = ActivityIndex(file: fixture.home.appending(path: "state/activity.json"), maxFileSize: 1024)
        let snapshot = try await index.refresh([
            ActivityLocation(agent: .claude, source: .claudeTranscripts, roots: [fixture.home.appending(path: "logs")])
        ])
        let coverage = try #require(snapshot.coverage[.claude])
        #expect(coverage.malformedLines == 1)
        #expect(coverage.skippedTooLarge == 1)
        #expect(coverage.files == 2)
        #expect(snapshot.buckets.map(\.successes) == [1])
    }

    @Test func skipsAnOversizedLineEvenWhenItsNewlineFitsInTheSameChunk() throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let file = fixture.url("log.jsonl")
        var data = Data(repeating: 0x20, count: LineReader.maxLineLength + 1)
        data.append(contentsOf: "\n{}\n".utf8)
        try data.write(to: file)

        var lines: [Data] = []
        let result = try LineReader.read(file, from: 0) { lines.append($0) }
        #expect(lines == [Data("{}".utf8)])
        #expect(result.oversizedLines == 1)
        #expect(result.end == UInt64(data.count))
    }

    @Test func keepsTheCursorAtARecordBoundaryUntilAnOversizedLineEnds() throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let file = fixture.url("log.jsonl")
        let first = Data("{}\n".utf8)
        var data = first
        data.append(Data(repeating: 0x20, count: LineReader.maxLineLength + LineReader.chunkSize * 2))
        try data.write(to: file)

        var lines: [Data] = []
        let before = try LineReader.read(file, from: 0) { lines.append($0) }
        #expect(lines == [Data("{}".utf8)])
        #expect(before.oversizedLines == 1)
        #expect(before.end == UInt64(first.count))

        try fixture.append("{\"ignored\":true}\n{\"next\":true}\n", to: "log.jsonl")
        lines.removeAll()
        let after = try LineReader.read(file, from: before.end) { lines.append($0) }
        #expect(lines == [Data(#"{"next":true}"#.utf8)])
        #expect(after.oversizedLines == 1)
    }

    @Test func geminiReplacesAnAlreadyCountedOutcomeWhenTheCallIsPatched() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let path = ".gemini/tmp/app/chats/session-patched.jsonl"
        try fixture.write("""
            {"sessionId":"g1"}
            {"id":"m1","type":"gemini","timestamp":"2026-04-01T10:00:00Z","model":"gemini-3-pro","toolCalls":[{"id":"c1","name":"activate_skill","args":{"name":"pdf-tools"},"status":"success"}]}

            """, to: path)

        let before = try await fixture.library.refreshActivity(agents: [.gemini])
        #expect(before.buckets.map(\.successes) == [1])
        try fixture.append(#"{"$patch":{"id":"m1","toolCalls":[{"id":"c1","status":"error"}]}}"# + "\n", to: path)
        let after = try await fixture.library.refreshActivity(agents: [.gemini])
        #expect(after.buckets.map(\.successes) == [0])
        #expect(after.buckets.map(\.failures) == [1])
        let unchanged = try await fixture.library.refreshActivity(agents: [.gemini])
        #expect(unchanged.buckets == after.buckets)
    }

    @Test func geminiReadsJSONLAndLegacyChatsWithProjectsAndFailures() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write(#"{"projects":{"/Users/me/Projects/app":"app"}}"#, to: ".gemini/projects.json")
        let path = ".gemini/tmp/app/chats/session-2026-11-24T10-00-abcd1234.jsonl"
        try fixture.write("""
            {"sessionId":"g1","projectHash":"ff","startTime":"2026-11-24T10:00:00.000Z","kind":"main","directories":["/elsewhere"]}
            {"id":"u1","timestamp":"2026-11-24T10:00:00.000Z","type":"user","content":[{"text":"secret prompt words"}]}
            {"id":"m1","timestamp":"2026-11-24T10:00:00.500Z","type":"gemini","model":"gemini-3-pro","content":[],"toolCalls":[{"id":"c1","name":"activate_skill","args":{"name":"pdf-tools"},"status":"executing","timestamp":"2026-11-24T10:00:01.000Z"},{"id":"c2","name":"activate_skill","args":{"name":"pdf-tools"},"status":"error","timestamp":"2026-11-24T10:00:02.000Z"},{"id":"c3","name":"activate_skill","args":{"name":"pdf-tools"},"status":"cancelled"}]}
            {"$patch":{"id":"m1","toolCalls":[{"id":"c1","status":"success","result":[]}]}}
            {"id":"m2","timestamp":"2026-11-24T10:05:00.000Z","type":"gemini","model":"gemini-3-flash","toolCalls":[{"id":"c4","name":"activate_skill","args":{"name":"other"},"status":"success"}]}

            """, to: path)
        try fixture.write("""
            {"sessionId":"g0","projectHash":"aa","messages":[{"id":"l1","type":"gemini","timestamp":"2026-10-01T10:00:00Z","model":"gemini-2","toolCalls":[{"name":"activate_skill","id":"legacy","status":"success","args":{"name":"pdf-tools"}}]}]}
            """, to: ".gemini/tmp/3f9e0c/chats/session-old.json")

        var snapshot = try await fixture.library.refreshActivity(agents: [.gemini])
        let pdf = snapshot.buckets.filter { $0.key.skillName == "pdf-tools" }
        #expect(pdf.map(\.successes).reduce(0, +) == 2)
        #expect(pdf.map(\.failures).reduce(0, +) == 1)
        let current = try #require(pdf.first { $0.key.model == "gemini-3-pro" && $0.successes == 1 })
        #expect(current.key.project == "/Users/me/Projects/app")
        #expect(snapshot.buckets.contains { $0.key.skillName == "other" })

        // A rewind removes a call counted before.
        try fixture.append(#"{"$rewindTo":"m1"}"# + "\n", to: path)
        snapshot = try await fixture.library.refreshActivity(agents: [.gemini])
        #expect(!snapshot.buckets.contains { $0.key.skillName == "other" })
        #expect(snapshot.buckets.filter { $0.key.skillName == "pdf-tools" }.map(\.total).reduce(0, +) == 3)
    }

    @Test func codexSeparatesExplicitSelectionsFromInferredReads() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let codexHome = fixture.home.appending(path: "custom-codex")
        let library = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "state"),
                              environment: ["CODEX_HOME": codexHome.path])
        let rollout = """
            {"timestamp":"2026-11-11T18:50:02.055Z","ordinal":0,"type":"session_meta","payload":{"session_id":"x1","id":"x1","timestamp":"2026-11-11T18:50:00.242Z","cwd":"/Users/me/Projects/app","originator":"Codex Desktop","cli_version":"0.167.0","git":{"branch":"dev"}}}
            {"timestamp":"2026-11-11T18:50:02.749Z","ordinal":9,"type":"turn_context","payload":{"turn_id":"t1","cwd":"/Users/me/Projects/app","model":"gpt-6.1-sol","effort":"high"}}
            {"timestamp":"2026-11-11T18:50:10.335Z","ordinal":15,"type":"response_item","payload":{"type":"custom_tool_call","status":"completed","call_id":"call_1","name":"exec","input":"text(await tools.exec_command({cmd:\\"cat /Users/me/.codex/skills/ce-code-review/SKILL.md\\",\\"max_output_tokens\\":7000}));"}}
            {"timestamp":"2026-11-11T18:50:11.000Z","ordinal":16,"type":"response_item","payload":{"type":"function_call","call_id":"call_2","name":"shell","arguments":"{\\"command\\":[\\"bash\\",\\"-lc\\",\\"sed -n 200,400p /Users/me/.codex/skills/ce-code-review/SKILL.md\\"]}"}}
            {"timestamp":"2026-11-11T18:50:12.000Z","ordinal":17,"type":"response_item","payload":{"type":"function_call","call_id":"call_3","name":"shell","arguments":"{\\"command\\":[\\"bash\\",\\"-lc\\",\\"rg secret /Users/me/.codex/skills/other/SKILL.md\\"]}"}}
            {"timestamp":"2026-11-13T16:04:10.000Z","ordinal":20,"type":"turn_context","payload":{"turn_id":"t2","cwd":"/Users/me/Projects/app","model":"gpt-6.1-sol"}}
            {"timestamp":"2026-11-13T16:04:11.828Z","ordinal":21,"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Please follow [$interface-details](/Users/me/.agents/skills/interface-details/SKILL.md) secret prompt words"}],"internal_chat_message_metadata_passthrough":{"turn_id":"t2","content_item_kinds":["user.text"]}}}
            {"timestamp":"2026-11-13T16:04:11.831Z","ordinal":22,"type":"response_item","payload":{"type":"message","id":"msg_01","role":"user","content":[{"type":"input_text","text":"<skill>\\n<name>interface-details</name>\\n<path>/Users/me/.agents/skills/interface-details/SKILL.md</path>\\n---\\nname: interface-details\\n"}],"internal_chat_message_metadata_passthrough":{"turn_id":"t2","content_item_kinds":["skills.selected_skill_instructions"]}}}
            {"timestamp":"2026-11-13T16:04:20.000Z","ordinal":23,"type":"response_item","payload":{"type":"function_call","call_id":"call_4","name":"shell","arguments":"{\\"command\\":\\"cat /Users/me/.agents/skills/interface-details/SKILL.md\\"}"}}
            """
        try fixture.write(rollout, to: "custom-codex/sessions/2026/11/11/rollout-2026-11-11T18-50-00-x1.jsonl")
        // A forked session repeats earlier lines; nothing is counted twice.
        try fixture.write(rollout, to: "custom-codex/sessions/2026/11/12/rollout-2026-11-12T10-00-00-x2.jsonl")

        let snapshot = try await library.refreshActivity(agents: [.codex])
        #expect(snapshot.buckets.count == 2)
        let inferred = try #require(snapshot.buckets.first { $0.key.evidence == .inferred })
        #expect(inferred.key.skillName == "ce-code-review")
        #expect(inferred.key.skillPath == "/Users/me/.codex/skills/ce-code-review")
        #expect(inferred.successes == 1)
        #expect(inferred.key.model == "gpt-6.1-sol")
        #expect(inferred.key.trigger == .model)
        let selected = try #require(snapshot.buckets.first { $0.key.evidence == .observed })
        #expect(selected.key.skillName == "interface-details")
        #expect(selected.key.trigger == .user)
        #expect(selected.successes == 1)
        #expect(selected.key.project == "/Users/me/Projects/app")
    }

    @Test func openCodeReadsBothSchemasReadOnly() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let folder = fixture.home.appending(path: "xdg/opencode")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let database = folder.appending(path: "opencode.db")
        try sqlite(database, """
            CREATE TABLE session_v2(id TEXT PRIMARY KEY, project_id TEXT, directory TEXT, model TEXT, time_created INTEGER);
            CREATE TABLE session_message(id TEXT PRIMARY KEY, session_id TEXT, type TEXT, seq INTEGER, data TEXT);
            CREATE TABLE session_part(message_id TEXT, session_id TEXT, ordinal INTEGER, type TEXT, call_id TEXT, data TEXT);
            INSERT INTO session_v2 VALUES('ses_1','p','/Users/me/Projects/app','{"id":"claude-opus-5-5","providerID":"anthropic"}',0);
            INSERT INTO session_message VALUES('msg_1','ses_1','assistant',1,'{"agent":"build","model":{"id":"gpt-6","providerID":"openai"},"time":{"created":1795000000000}}');
            INSERT INTO session_part VALUES('msg_1','ses_1',0,'tool','call_v2','{"type":"tool","id":"prt_1","name":"skill","state":{"status":"completed","input":{"id":"pdf"},"content":"secret prompt words","metadata":{"name":"pdf","directory":"/Users/me/.config/opencode/skills/pdf"}},"time":{"created":1795000000000}}');
            INSERT INTO session_part VALUES('msg_1','ses_1',1,'tool','call_v2b','{"type":"tool","id":"prt_2","name":"skill","state":{"status":"error","input":{"id":"pdf"},"error":"missing"},"time":{"created":1795000100000}}');
            INSERT INTO session_part VALUES('msg_1','ses_1',2,'tool','call_v2c','{"type":"tool","id":"prt_3","name":"read","state":{"status":"completed","input":{"id":"pdf"}},"time":{"created":1795000100000}}');
            CREATE TABLE session(id TEXT PRIMARY KEY, directory TEXT);
            CREATE TABLE message(id TEXT PRIMARY KEY, session_id TEXT, data TEXT);
            CREATE TABLE part(id TEXT PRIMARY KEY, message_id TEXT, session_id TEXT, data TEXT);
            INSERT INTO session VALUES('s_old','/Users/me/Projects/old');
            INSERT INTO message VALUES('m_old','s_old','{"modelID":"claude-sonnet-4","providerID":"anthropic","path":{"cwd":"/Users/me/Projects/old","root":"/"}}');
            INSERT INTO part VALUES('p_old','m_old','s_old','{"type":"tool","callID":"call_v1","tool":"skill","state":{"status":"completed","input":{"name":"docx"},"output":"<skill_content>","title":"Loaded skill: docx","metadata":{"name":"docx","dir":"/Users/me/.claude/skills/docx"},"time":{"start":1790000000000,"end":1790000001000}}}');
            """)
        let before = try Data(contentsOf: database)
        let library = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "state"),
                              environment: ["XDG_DATA_HOME": fixture.home.appending(path: "xdg").path])
        let snapshot = try await library.refreshActivity(agents: [.openCode])
        #expect(try Data(contentsOf: database) == before)

        let pdf = snapshot.buckets.filter { $0.key.skillName == "pdf" }
        #expect(pdf.map(\.successes).reduce(0, +) == 1)
        #expect(pdf.map(\.failures).reduce(0, +) == 1)
        let success = try #require(pdf.first { $0.successes == 1 })
        #expect(success.key.model == "gpt-6")
        #expect(success.key.project == "/Users/me/Projects/app")
        #expect(success.key.skillPath == "/Users/me/.config/opencode/skills/pdf")
        let docx = try #require(snapshot.buckets.first { $0.key.skillName == "docx" })
        #expect(docx.key.model == "claude-sonnet-4")
        #expect(docx.key.project == "/Users/me/Projects/old")
    }

    @Test func openCodeToleratesMissingTables() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let database = fixture.home.appending(path: "opencode.db")
        try sqlite(database, "CREATE TABLE unrelated(id TEXT);")
        let library = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "state"),
                              environment: ["OPENCODE_DB": database.path])
        let snapshot = try await library.refreshActivity(agents: [.openCode])
        #expect(snapshot.buckets.isEmpty)
        #expect(snapshot.coverage[.openCode]?.files == 1)
        #expect(snapshot.coverage[.openCode]?.unreadable == 0)
    }

    @Test func copilotReadsSkillInvokedEventsWithTriggers() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write("""
            {"id":"e0","timestamp":"2026-11-24T09:59:00.000Z","type":"session.start","data":{"sessionId":"cp1","selectedModel":"gpt-6","context":{"cwd":"/Users/me/Projects/app"}}}
            {"id":"e1","parentId":"e0","timestamp":"2026-11-24T10:00:00.000Z","type":"skill.invoked","data":{"name":"pdf","path":"/Users/me/.copilot/skills/pdf/SKILL.md","content":"secret prompt words","trigger":"agent-invoked","source":"personal-copilot","model":"claude-opus-5-5"}}
            {"id":"e2","timestamp":"2026-11-24T10:01:00.000Z","type":"skill.invoked","data":{"name":"pdf","path":"/Users/me/.copilot/skills/pdf/SKILL.md","trigger":"user-invoked"}}
            {"id":"e3","timestamp":"2026-11-24T10:02:00.000Z","type":"skill.invoked","data":{"name":"pdf","trigger":"context-load"}}
            {"id":"e4","timestamp":"2026-11-24T10:03:00.000Z","type":"assistant.message","data":{"content":"secret"}}
            """, to: ".copilot/session-state/cp1/events.jsonl")
        let snapshot = try await fixture.library.refreshActivity(agents: [.copilot])
        #expect(Set(snapshot.buckets.map(\.key.trigger)) == [.model, .user, .automatic])
        let agentInvoked = try #require(snapshot.buckets.first { $0.key.trigger == .model })
        #expect(agentInvoked.key.model == "claude-opus-5-5")
        #expect(agentInvoked.key.skillPath == "/Users/me/.copilot/skills/pdf")
        let userInvoked = try #require(snapshot.buckets.first { $0.key.trigger == .user })
        #expect(userInvoked.key.model == "gpt-6")
        #expect(userInvoked.key.project == "/Users/me/Projects/app")
    }

    @Test func copilotWithoutHistoryReportsNothing() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        let snapshot = try await fixture.library.refreshActivity(agents: [.copilot, .qwen, .openCode])
        #expect(snapshot.buckets.isEmpty)
        #expect(snapshot.coverage.values.allSatisfy { !$0.foundHistory && $0.files == 0 })
        #expect(snapshot.scannedAgents.isEmpty)
    }

    @Test func qwenPairsSkillCallsWithResponses() async throws {
        let fixture = try ActivityFixture()
        defer { fixture.cleanUp() }
        try fixture.write("""
            {"uuid":"u1","parentUuid":null,"sessionId":"q1","timestamp":"2026-11-24T10:00:00.000Z","type":"assistant","cwd":"/Users/me/Projects/app","model":"qwen3-coder","message":{"role":"model","parts":[{"functionCall":{"id":"fc1","name":"skill","args":{"skill":"pdf"}}},{"functionCall":{"id":"fc2","name":"skill","args":{"skill":"ext:docs"}}},{"functionCall":{"id":"fc3","name":"skill","args":{"skill":"never-answered"}}}]}}
            {"uuid":"u2","parentUuid":"u1","sessionId":"q1","timestamp":"2026-11-24T10:00:01.000Z","type":"tool_result","cwd":"/Users/me/Projects/app","message":{"role":"user","parts":[{"functionResponse":{"id":"fc1","name":"skill","response":{"output":"secret prompt words"}}},{"functionResponse":{"id":"fc2","name":"skill","response":{"error":"Skill not found"}}}]}}
            """, to: ".qwen/projects/-Users-me-Projects-app/chats/q1.jsonl")
        let snapshot = try await fixture.library.refreshActivity(agents: [.qwen])
        let pdf = try #require(snapshot.buckets.first { $0.key.skillName == "pdf" })
        #expect(pdf.successes == 1)
        #expect(pdf.key.model == "qwen3-coder")
        #expect(pdf.key.project == "/Users/me/Projects/app")
        let docs = try #require(snapshot.buckets.first { $0.key.skillName == "ext:docs" })
        #expect(docs.failures == 1)
        #expect(!snapshot.buckets.contains { $0.key.skillName == "never-answered" })
    }

    private func sqlite(_ url: URL, _ script: String) throws {
        var database: OpaquePointer?
        guard sqlite3_open(url.path, &database) == SQLITE_OK else { throw AtlasError("open") }
        defer { sqlite3_close(database) }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, script, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "exec"
            sqlite3_free(error)
            throw AtlasError(message)
        }
    }
}

struct ActivityFixture {
    let home: URL
    var state: URL { home.appending(path: "atlas-state") }
    let library: Library

    init() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "skills-atlas-activity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        library = Library(home: home, stateDirectory: home.appending(path: "atlas-state"), environment: [:])
    }

    func url(_ relative: String) -> URL { home.appending(path: relative) }

    func write(_ content: String, to relative: String) throws {
        let url = url(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: false, encoding: .utf8)
    }

    func append(_ content: String, to relative: String) throws {
        let handle = try FileHandle(forWritingTo: url(relative))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(content.utf8))
    }

    @discardableResult
    func makeSkill(at relative: String, name: String = "example") throws -> URL {
        let folder = url(relative)
        try write("---\nname: \(name)\ndescription: Test instructions\n---\n# Instructions\n", to: relative + "/SKILL.md")
        return folder
    }

    func cleanUp() { try? FileManager.default.removeItem(at: home) }
}
