import Foundation

/// Codex rollouts (`$CODEX_HOME/sessions/**/rollout-*.jsonl`).
///
/// An explicit `$skill` selection is persisted as an injected user message
/// (`<skill><name>…</name><path>…</path>`), which is observed evidence. Codex writes no event when the
/// model picks a skill itself; it reads `SKILL.md` with a shell command. Atlas counts such reads as
/// inferred, once per skill per turn.
struct CodexParser: ActivityLineParser {
    var session: String?
    var project: String?
    var model: String?
    var turn: String?
    var selectedThisTurn: Set<String> = []

    init() {}

    nonisolated(unsafe) private static let namePattern = /<name>([^<\n]+)<\/name>/
    nonisolated(unsafe) private static let pathPattern = /<path>([^<\n]+)<\/path>/
    nonisolated(unsafe) private static let skillFilePattern = /[^\s"'`\\(){}\[\]<>|;&=,]*SKILL\.md/
    nonisolated(unsafe) private static let readCommandPattern = /(^|[\s"'(;&|])(cat|sed|head|tail|nl|less|more|bat|view)\s/
    private static let shellTools: Set<String> = ["shell", "exec_command", "exec", "local_shell", "container.exec", "unified_exec"]

    mutating func consume(_ line: Data, context: ParseContext, emit: (ActivityEvent) -> Void) -> Bool {
        guard line.contains("<skill>") || line.contains("SKILL.md") || line.contains("session_meta")
            || line.contains("turn_context") || line.contains("thread_settings")
        else { return true }
        guard let object = line.jsonObject else { return false }
        let payload = object.object("payload") ?? [:]
        let date = ActivityDates.parse(object["timestamp"])

        switch object.string("type") {
        case "session_meta":
            session = payload.string("id") ?? payload.string("session_id") ?? session
            project = payload.string("cwd") ?? project
        case "turn_context":
            turn = payload.string("turn_id") ?? turn
            model = payload.string("model") ?? model
            project = payload.string("cwd") ?? project
            selectedThisTurn.removeAll()
        case "event_msg":
            if payload.string("type") == "thread_settings_applied", let settings = payload.object("thread_settings") {
                model = settings.string("model") ?? model
                project = settings.string("cwd") ?? project
            }
        case "response_item":
            guard let date else { return true }
            switch payload.string("type") {
            case "message" where payload.string("role") == "user":
                let metadata = payload.object("internal_chat_message_metadata_passthrough")
                let turnID = metadata?.string("turn_id") ?? turn
                for text in ClaudeParser.texts(payload["content"]) + Self.inputTexts(payload["content"]) {
                    guard text.hasPrefix("<skill>"), let name = text.firstMatch(of: Self.namePattern).map({ String($0.1) })
                    else { continue }
                    let path = text.firstMatch(of: Self.pathPattern).map { String($0.1) }
                    let anchor = payload.string("id") ?? turnID ?? "\(session ?? context.file.path)|\(date.timeIntervalSince1970)"
                    if let path { selectedThisTurn.insert(ActivityEvent.folderPath(path)) }
                    emit(ActivityEvent(id: "selected:\(anchor):\(name)", agent: context.agent, skillName: name, skillPath: path,
                                       model: model, project: project, sessionID: session, date: date, trigger: .user))
                }
            case "function_call", "custom_tool_call", "local_shell_call":
                guard let command = Self.command(in: payload) else { return true }
                for path in Self.skillFilesRead(by: command, cwd: project) {
                    let folder = ActivityEvent.folderPath(path)
                    guard selectedThisTurn.insert(folder).inserted else { continue }
                    let anchor = turn ?? payload.string("call_id") ?? "\(session ?? context.file.path)|\(date.timeIntervalSince1970)"
                    emit(ActivityEvent(id: "read:\(anchor):\(folder)", agent: context.agent,
                                       skillName: URL(fileURLWithPath: folder).lastPathComponent, skillPath: folder,
                                       model: model, project: project, sessionID: session, date: date,
                                       evidence: .inferred, trigger: .model))
                }
            default:
                break
            }
        default:
            break
        }
        return true
    }

    mutating func finish(context: ParseContext, emit: (ActivityEvent) -> Void) {}

    private static func inputTexts(_ content: Any?) -> [String] {
        (content as? [[String: Any]] ?? []).compactMap { $0.string("type") == "input_text" ? $0.string("text") : nil }
    }

    private static func command(in payload: [String: Any]) -> String? {
        switch payload.string("type") {
        case "function_call":
            guard let name = payload.string("name"), shellTools.contains(name) else { return nil }
            return payload.string("arguments")
        case "custom_tool_call":
            guard let name = payload.string("name"), shellTools.contains(name) else { return nil }
            return payload.string("input")
        default:
            let command = payload.object("action")?["command"]
            return (command as? [String])?.joined(separator: " ") ?? command as? String
        }
    }

    /// Paths of `SKILL.md` files a shell command reads, following Codex's own implicit-use heuristic
    /// loosely: a read command such as `cat` or `sed`, and no output redirection.
    static func skillFilesRead(by command: String, cwd: String?) -> [String] {
        guard command.contains("SKILL.md"), command.firstMatch(of: readCommandPattern) != nil,
              !command.contains("apply_patch"), !command.contains("tee ")
        else { return [] }
        var paths: [String] = []
        for match in command.matches(of: skillFilePattern) {
            let before = command[..<match.range.lowerBound].trimmingCharacters(in: .whitespaces)
            if before.hasSuffix(">") { continue }
            var path = String(match.output)
            if path.hasPrefix("~/") { continue }
            if !path.hasPrefix("/") {
                guard let cwd, path.contains("/") else { continue }
                path = URL(fileURLWithPath: cwd).appending(path: path).standardizedFileURL.path
            }
            if !paths.contains(path) { paths.append(path) }
        }
        return paths
    }
}

/// GitHub Copilot CLI session events (`~/.copilot/session-state/*/events.jsonl`). The folder layout is
/// unverified, so the reader looks for any `events.jsonl` there and reads `skill.invoked` events,
/// whose shape comes from the Copilot SDK's generated types.
struct CopilotParser: ActivityLineParser {
    var session: String?
    var project: String?
    var model: String?

    init() {}

    mutating func consume(_ line: Data, context: ParseContext, emit: (ActivityEvent) -> Void) -> Bool {
        guard line.contains("skill.invoked") || line.contains("session.") else { return true }
        guard let object = line.jsonObject else { return false }
        let data = object.object("data") ?? [:]
        switch object.string("type") {
        case "session.start", "session.resume":
            session = data.string("sessionId") ?? session
            project = data.object("context")?.string("cwd") ?? project
            model = data.string("selectedModel") ?? model
        case "session.model_change":
            model = data.string("newModel") ?? data.string("model") ?? data.string("selectedModel") ?? model
        case "skill.invoked":
            guard let name = data.string("name"), let date = ActivityDates.parse(object["timestamp"]) else { return true }
            let trigger: ActivityTrigger = switch data.string("trigger") {
            case "user-invoked": .user
            case "context-load": .automatic
            default: .model
            }
            let anchor = object.string("id") ?? "\(session ?? context.file.path)|\(date.timeIntervalSince1970)|\(name)"
            emit(ActivityEvent(id: "event:" + anchor, agent: context.agent, skillName: name, skillPath: data.string("path"),
                               model: data.string("model") ?? model, project: project,
                               sessionID: session ?? context.file.deletingLastPathComponent().lastPathComponent,
                               date: date, trigger: trigger))
        default:
            break
        }
        return true
    }

    mutating func finish(context: ParseContext, emit: (ActivityEvent) -> Void) {}
}

/// Qwen Code chats (`~/.qwen/projects/<project>/chats/<session>.jsonl`). The `skill` tool is a
/// Gemini-style `functionCall` in an assistant record, answered by a `functionResponse`.
struct QwenParser: ActivityLineParser {
    struct Call: Codable {
        var name: String
        var model: String?
        var date: Date
        var project: String?
        var session: String?
    }

    var pending: [String: Call] = [:]
    var unnamed: [Call] = []

    init() {}

    mutating func consume(_ line: Data, context: ParseContext, emit: (ActivityEvent) -> Void) -> Bool {
        guard line.contains("\"skill\"") || line.contains("Skill") else { return true }
        guard let object = line.jsonObject else { return false }
        let parts = object.object("message")?.objects("parts") ?? []
        let date = ActivityDates.parse(object["timestamp"])
        let session = object.string("sessionId")
        let project = object.string("cwd")

        for part in parts {
            if let call = part.object("functionCall"), call.string("name") == "skill",
               let name = call.object("args")?.string("skill"), let date {
                let record = Call(name: name, model: object.string("model"), date: date, project: project, session: session)
                if let id = call.string("id") { pending[id] = record } else { unnamed.append(record) }
            } else if let response = part.object("functionResponse"), response.string("name") == "skill" {
                let call: Call?
                let id = response.string("id")
                if let id { call = pending.removeValue(forKey: id) } else { call = unnamed.isEmpty ? nil : unnamed.removeFirst() }
                guard let call else { continue }
                let result = object.object("toolCallResult")
                let failed = response.object("response")?["error"] != nil || result?["error"] != nil
                    || result?.string("status") == "error"
                let anchor = id ?? object.string("uuid") ?? "\(call.session ?? context.file.path)|\(call.date.timeIntervalSince1970)"
                emit(ActivityEvent(id: "call:\(anchor):\(call.name)", agent: context.agent, skillName: call.name,
                                   model: call.model, project: call.project ?? project, sessionID: call.session ?? session,
                                   date: call.date, outcome: failed ? .failure : .success))
            }
        }
        return true
    }

    mutating func finish(context: ParseContext, emit: (ActivityEvent) -> Void) {
        if pending.count > 256 { pending.removeAll() }
        if unnamed.count > 256 { unnamed.removeAll() }
    }
}
