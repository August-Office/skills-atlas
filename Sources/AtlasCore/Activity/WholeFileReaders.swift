import Foundation
import SQLite3

/// Gemini CLI chats (`~/.gemini/tmp/<project>/chats/session-*.jsonl`, and legacy `.json`).
///
/// JSONL chats can rewind or patch earlier messages, so Atlas re-reads a changed chat whole and
/// replaces what it counted from that file before.
enum GeminiReader {
    struct Call {
        var name: String
        var status: String?
        var date: Date?
    }

    struct Message {
        var model: String?
        var date: Date?
        var calls: [(id: String, call: Call)] = []
    }

    struct Output {
        var events: [ActivityEvent] = []
        var malformed = 0
        var oversized = 0
    }

    static func read(_ url: URL, context: ParseContext) throws -> Output {
        var output = Output()
        var session: String?
        var directory: String?
        var order: [String] = []
        var messages: [String: Message] = [:]

        func record(_ row: [String: Any]) {
            guard let id = row.string("id") else { return }
            if messages[id] == nil { order.append(id) }
            var message = Message(model: row.string("model"), date: ActivityDates.parse(row["timestamp"]))
            if row.string("type") == "gemini" {
                for call in row.objects("toolCalls") {
                    guard call.string("name") == "activate_skill", let callID = call.string("id"),
                          let name = call.object("args")?.string("name")
                    else { continue }
                    message.calls.append((callID, Call(name: name, status: call.string("status"),
                                                       date: ActivityDates.parse(call["timestamp"]))))
                }
            }
            messages[id] = message
        }

        func apply(_ row: [String: Any]) {
            if let value = row.object("$set"), let snapshot = value["messages"] as? [[String: Any]] {
                order.removeAll()
                messages.removeAll()
                snapshot.forEach(record)
            } else if let rewind = row.string("$rewindTo") {
                guard let index = order.firstIndex(of: rewind) else { return }
                for id in order[(index + 1)...] { messages[id] = nil }
                order.removeSubrange((index + 1)...)
            } else if let patch = row.object("$patch") {
                if let removed = patch["removeIds"] as? [String] {
                    let ids = Set(removed)
                    order.removeAll(where: ids.contains)
                    for id in ids { messages[id] = nil }
                }
                if let id = patch.string("id"), var message = messages[id] {
                    for update in patch.objects("toolCalls") {
                        guard let callID = update.string("id"), let status = update.string("status"),
                              let index = message.calls.firstIndex(where: { $0.id == callID })
                        else { continue }
                        message.calls[index].call.status = status
                    }
                    messages[id] = message
                }
            } else if row["id"] != nil {
                record(row)
            } else if row["sessionId"] != nil {
                session = row.string("sessionId") ?? session
                directory = (row["directories"] as? [String])?.first ?? directory
            }
        }

        if url.pathExtension == "json" {
            guard let document = try Data(contentsOf: url).jsonObject else {
                output.malformed += 1
                return output
            }
            session = document.string("sessionId")
            document.objects("messages").forEach(record)
        } else {
            let result = try LineReader.read(url, from: 0) { line in
                guard let row = line.jsonObject else { output.malformed += 1; return }
                apply(row)
            }
            output.oversized = result.oversizedLines
        }

        let project = context.project ?? directory
        for id in order {
            guard let message = messages[id] else { continue }
            for (callID, call) in message.calls {
                let outcome: ActivityOutcome
                switch call.status {
                case "success": outcome = .success
                case "error": outcome = .failure
                default: continue  // cancelled, or still running
                }
                guard let date = call.date ?? message.date else { continue }
                output.events.append(ActivityEvent(
                    id: "call:" + callID, agent: context.agent, skillName: call.name, model: message.model,
                    project: project, sessionID: session, date: date, outcome: outcome
                ))
            }
        }
        return output
    }

    /// Maps each project slug in `~/.gemini/tmp` to its folder, from `~/.gemini/projects.json`.
    static func projectFolders(geminiHome: URL) -> [String: String] {
        guard let data = readConfigFile(geminiHome.appending(path: "projects.json"), limit: 8 << 20),
              let projects = data.jsonObject?["projects"] as? [String: String]
        else { return [:] }
        var folders: [String: String] = [:]
        for (path, slug) in projects { folders[slug] = path }
        return folders
    }
}

/// OpenCode's SQLite database. Atlas opens it read-only and never writes to it.
enum OpenCodeReader {
    struct Output {
        var events: [ActivityEvent] = []
        var busy = false
        var tablesFound = false
    }

    struct Row {
        var callID: String?
        var partID: String?
        var status: String?
        var name: String?
        var directory: String?
        var time: Double?
        var session: String?
        var model: String?
        var project: String?
    }

    // v2: session_v2, session_message, session_part. Only small fields are extracted; tool output is never read.
    static let modernQuery = """
        SELECT p.call_id, json_extract(p.data,'$.id'), json_extract(p.data,'$.state.status'),
               json_extract(p.data,'$.state.input.id'), json_extract(p.data,'$.state.metadata.directory'),
               json_extract(p.data,'$.time.created'), p.session_id,
               COALESCE(json_extract(m.data,'$.model.id'), json_extract(s.model,'$.id')), s.directory
        FROM session_part p
        LEFT JOIN session_message m ON m.id = p.message_id
        LEFT JOIN session_v2 s ON s.id = p.session_id
        WHERE json_extract(p.data,'$.type') = 'tool' AND json_extract(p.data,'$.name') = 'skill'
        """
    static let modernFallbackQuery = """
        SELECT NULL, json_extract(p.data,'$.id'), json_extract(p.data,'$.state.status'),
               json_extract(p.data,'$.state.input.id'), json_extract(p.data,'$.state.metadata.directory'),
               json_extract(p.data,'$.time.created'), p.session_id, NULL, NULL
        FROM session_part p
        WHERE json_extract(p.data,'$.type') = 'tool' AND json_extract(p.data,'$.name') = 'skill'
        """
    // v1 (up to v1.4.14): session, message, part.
    static let legacyQuery = """
        SELECT json_extract(p.data,'$.callID'), p.id, json_extract(p.data,'$.state.status'),
               json_extract(p.data,'$.state.input.name'), json_extract(p.data,'$.state.metadata.dir'),
               json_extract(p.data,'$.state.time.start'), p.session_id,
               json_extract(m.data,'$.modelID'), COALESCE(json_extract(m.data,'$.path.cwd'), s.directory)
        FROM part p
        LEFT JOIN message m ON m.id = p.message_id
        LEFT JOIN session s ON s.id = p.session_id
        WHERE json_extract(p.data,'$.type') = 'tool' AND json_extract(p.data,'$.tool') = 'skill'
        """
    static let legacyFallbackQuery = """
        SELECT json_extract(p.data,'$.callID'), p.id, json_extract(p.data,'$.state.status'),
               json_extract(p.data,'$.state.input.name'), json_extract(p.data,'$.state.metadata.dir'),
               json_extract(p.data,'$.state.time.start'), p.session_id, NULL, NULL
        FROM part p
        WHERE json_extract(p.data,'$.type') = 'tool' AND json_extract(p.data,'$.tool') = 'skill'
        """

    static func read(_ url: URL, agent: Agent) throws -> Output {
        var database: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &database, flags, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            throw AtlasError("Atlas couldn’t open the OpenCode database.")
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 500)

        var output = Output()
        var rows: [Row] = []
        for queries in [[modernQuery, modernFallbackQuery], [legacyQuery, legacyFallbackQuery]] {
            for query in queries {
                switch run(query, in: database) {
                case .rows(let found):
                    output.tablesFound = true
                    rows += found
                case .busy:
                    output.busy = true
                case .missing:
                    continue
                }
                break
            }
        }

        for row in rows {
            guard let name = row.name, let time = row.time else { continue }
            let outcome: ActivityOutcome
            switch row.status {
            case "completed": outcome = .success
            case "error": outcome = .failure
            default: continue
            }
            let anchor = row.callID ?? row.partID ?? "\(row.session ?? "")|\(time)|\(name)"
            output.events.append(ActivityEvent(
                id: "call:" + anchor, agent: agent, skillName: name, skillPath: row.directory, model: row.model,
                project: row.project, sessionID: row.session,
                date: Date(timeIntervalSince1970: time > 100_000_000_000 ? time / 1000 : time), outcome: outcome
            ))
        }
        return output
    }

    private enum QueryResult {
        case rows([Row])
        case busy
        case missing
    }

    private static func run(_ query: String, in database: OpaquePointer) -> QueryResult {
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(database, query, -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        guard prepared == SQLITE_OK, let statement else {
            return [SQLITE_BUSY, SQLITE_LOCKED].contains(prepared & 0xFF) ? .busy : .missing
        }
        func text(_ column: Int32) -> String? {
            guard sqlite3_column_type(statement, column) != SQLITE_NULL,
                  let value = sqlite3_column_text(statement, column) else { return nil }
            let string = String(cString: value)
            return string.isEmpty ? nil : string
        }
        var rows: [Row] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            if step != SQLITE_ROW {
                return [SQLITE_BUSY, SQLITE_LOCKED].contains(step & 0xFF) ? .busy : .rows(rows)
            }
            let time = sqlite3_column_type(statement, 5) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 5)
            rows.append(Row(callID: text(0), partID: text(1), status: text(2), name: text(3), directory: text(4),
                            time: time, session: text(6), model: text(7), project: text(8)))
        }
        return .rows(rows)
    }
}
