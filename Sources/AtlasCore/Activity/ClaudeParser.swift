import Foundation

struct ParseContext {
    var agent: Agent
    var file: URL
    /// A project path known from outside the file, such as Gemini's `projects.json`.
    var project: String?
}

/// A parser for an append-only JSONL log. Its state is carried between reads so a rescan only needs
/// the new lines, and it never holds message text.
protocol ActivityLineParser: Codable {
    init()
    /// Returns false when the line isn't valid JSON.
    mutating func consume(_ line: Data, context: ParseContext, emit: (ActivityEvent) -> Void) -> Bool
    /// Called after the last available line. Emits anything that was waiting for a following line.
    mutating func finish(context: ParseContext, emit: (ActivityEvent) -> Void)
}

/// Claude Code transcripts (`~/.claude/projects/**/*.jsonl`, including subagent transcripts).
///
/// Model calls are a `Skill` tool_use paired with its tool_result. Typed `/skill` commands are a
/// `<command-name>` user message, counted only when the `isMeta` "Base directory for this skill:"
/// message that confirms a skill (not a built-in command) follows.
struct ClaudeParser: ActivityLineParser {
    struct Call: Codable {
        var name: String
        var model: String?
        var date: Date
        var project: String?
        var session: String?
    }

    struct Command: Codable {
        var name: String
        var promptID: String?
        var key: String
        var date: Date
        var project: String?
        var session: String?
    }

    var pending: [String: Call] = [:]
    var directories: [String: String] = [:]
    var awaitingDirectory: [String: ActivityEvent] = [:]
    var command: Command?
    var awaitingModel: [ActivityEvent] = []

    init() {}

    nonisolated(unsafe) private static let commandPattern = /<command-name>\/?([^<\s]+)<\/command-name>/
    private static let directoryMarker = "Base directory for this skill: "

    mutating func consume(_ line: Data, context: ParseContext, emit: (ActivityEvent) -> Void) -> Bool {
        let relevant = line.contains("\"Skill\"") || line.contains("<command-name>") || command != nil
            || (!pending.isEmpty && (line.contains("tool_use_id") || line.contains("sourceToolUseID")))
            || (!awaitingDirectory.isEmpty && (line.contains("isMeta") || line.contains("\"assistant\"")))
            || (!awaitingModel.isEmpty && line.contains("\"assistant\""))
        guard relevant else { return true }
        guard let object = line.jsonObject else { return false }
        let message = object.object("message")
        let date = ActivityDates.parse(object["timestamp"])
        let project = object.string("cwd")
        let session = object.string("sessionId")

        switch object.string("type") {
        case "assistant":
            let model = message?.string("model").flatMap { $0.hasPrefix("<") ? nil : $0 }
            flushDirectories(emit: emit)
            command = nil
            if let model, !awaitingModel.isEmpty {
                for event in awaitingModel { emit(event.with(model: model)) }
                awaitingModel.removeAll()
            }
            guard let date else { return true }
            for part in message?.objects("content") ?? [] {
                guard part.string("type") == "tool_use", part.string("name") == "Skill",
                      let id = part.string("id"),
                      let name = part.object("input")?.string("skill")
                else { continue }
                pending[id] = Call(name: name, model: model, date: date, project: project, session: session)
            }

        case "user":
            let texts = Self.texts(message?["content"])
            if object["isMeta"] as? Bool == true {
                guard let directory = texts.lazy.compactMap(Self.directory(in:)).first else { return true }
                if let toolID = object.string("sourceToolUseID") {
                    if let event = awaitingDirectory.removeValue(forKey: toolID) {
                        emit(event.with(skillPath: directory))
                    } else {
                        directories[toolID] = directory
                    }
                } else if let command, command.promptID == nil || command.promptID == object.string("promptId") {
                    awaitingModel.append(ActivityEvent(
                        id: command.key, agent: context.agent, skillName: command.name, skillPath: directory,
                        project: command.project, sessionID: command.session, date: command.date, trigger: .user
                    ))
                    self.command = nil
                }
                return true
            }

            command = nil
            if let date, let match = texts.lazy.compactMap({ $0.firstMatch(of: Self.commandPattern) }).first {
                let name = String(match.1)
                let promptID = object.string("promptId")
                let anchor = promptID ?? object.string("uuid") ?? "\(session ?? context.file.path)|\(date.timeIntervalSince1970)"
                command = Command(name: name, promptID: promptID, key: "command:\(anchor):\(name)",
                                  date: date, project: project, session: session)
            }

            let failedResult = object.object("toolUseResult")?["success"] as? Bool == false
            for part in message?.objects("content") ?? [] {
                guard part.string("type") == "tool_result", let id = part.string("tool_use_id"),
                      let call = pending.removeValue(forKey: id)
                else { continue }
                let failed = part["is_error"] as? Bool == true || failedResult
                let event = ActivityEvent(
                    id: "tool:" + id, agent: context.agent, skillName: call.name, skillPath: directories.removeValue(forKey: id),
                    model: call.model, project: call.project ?? project, sessionID: call.session ?? session,
                    date: call.date, outcome: failed ? .failure : .success
                )
                if event.skillPath == nil, !failed {
                    awaitingDirectory[id] = event
                } else {
                    emit(event)
                }
            }

        default:
            break
        }
        return true
    }

    mutating func finish(context: ParseContext, emit: (ActivityEvent) -> Void) {
        flushDirectories(emit: emit)
        awaitingModel.forEach(emit)
        awaitingModel.removeAll()
        // Answers for very old unanswered calls will never come. Keep the state small.
        if pending.count > 256 {
            let keep = pending.sorted { $0.value.date > $1.value.date }.prefix(256)
            pending = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        if directories.count > 256 { directories.removeAll() }
    }

    private mutating func flushDirectories(emit: (ActivityEvent) -> Void) {
        guard !awaitingDirectory.isEmpty else { return }
        awaitingDirectory.values.sorted { $0.id < $1.id }.forEach(emit)
        awaitingDirectory.removeAll()
    }

    static func texts(_ content: Any?) -> [String] {
        if let text = content as? String { return [text] }
        return (content as? [[String: Any]] ?? []).compactMap { $0.string("type") == "text" ? $0.string("text") : nil }
    }

    static func directory(in text: String) -> String? {
        guard let range = text.range(of: directoryMarker) else { return nil }
        let rest = text[range.upperBound...]
        let path = rest.prefix { $0 != "\n" && $0 != "\r" }.trimmingCharacters(in: .whitespaces)
        return path.hasPrefix("/") ? path : nil
    }
}

extension ActivityEvent {
    func with(model: String? = nil, skillPath: String? = nil) -> ActivityEvent {
        ActivityEvent(id: id, agent: agent, skillName: skillName, skillPath: skillPath ?? self.skillPath,
                      model: model ?? self.model, project: project, sessionID: sessionID, date: date,
                      outcome: outcome, evidence: evidence, trigger: trigger)
    }
}
