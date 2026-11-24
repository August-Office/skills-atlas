import Foundation

public struct ModelActivity: Identifiable, Sendable {
    public var id: String { agent.rawValue + ":" + model }
    public let agent: Agent
    public let model: String
    public var count: Int
    public var lastUsed: Date
}

public struct ActivityReport: Sendable {
    public let scanned: Int
    public let skipped: Int
    public let generatedAt: Date
    public let callsByDay: [Date: Int]
    public var totalCalls: Int { callsByDay.values.reduce(0, +) }
    fileprivate let source: Agent
    fileprivate let skills: [String: [String: ModelActivity]]

    public func activity(for skill: Skill) -> [ModelActivity] {
        var models: [String: ModelActivity] = [:]
        let locations = skill.locations.filter { $0.agents.contains(source) && $0.scope != .cache }
        let names = source == .claude ? locations.compactMap(\.activityName) : locations.map { $0.manifest.name }
        for name in Set(names) {
            for activity in skills[name]?.values ?? [:].values {
                var model = models[activity.model] ?? ModelActivity(
                    agent: source, model: activity.model, count: 0, lastUsed: activity.lastUsed
                )
                model.count += activity.count
                model.lastUsed = max(model.lastUsed, activity.lastUsed)
                models[activity.model] = model
            }
        }
        return models.values.sorted {
            $0.lastUsed == $1.lastUsed ? $0.model < $1.model : $0.lastUsed > $1.lastUsed
        }
    }
}

enum ActivityReader {
    struct Invocation {
        let name: String
        let model: String
        let date: Date
    }

    static func scan(root: URL, source: Agent) throws -> ActivityReport {
        let manager = FileManager.default
        if exists(root), !manager.isReadableFile(atPath: root.path) {
            throw AtlasError("Can’t read the \(source.name) history folder.")
        }
        var folders = children(root)
        var files: [(url: URL, modified: Date)] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        while let url = folders.popLast() {
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink == false else { continue }
            if values.isDirectory == true {
                folders.append(contentsOf: children(url))
            } else if values.isRegularFile == true, isTranscript(url, source: source) {
                files.append((url, values.contentModificationDate ?? .distantPast))
            }
        }
        files.sort { $0.modified > $1.modified }

        var skills: [String: [String: ModelActivity]] = [:]
        var callsByDay: [Date: Int] = [:]
        let calendar = Calendar.current
        var seen = Set<String>()
        var scanned = 0
        for entry in files.prefix(200) {
            guard let handle = try? FileHandle(forReadingFrom: entry.url) else { continue }
            defer { try? handle.close() }
            guard let length = try? handle.seekToEnd(), length <= 32 * 1024 * 1024 else { continue }
            guard (try? handle.seek(toOffset: 0)) != nil,
                  let data = try? handle.read(upToCount: Int(length)) else { continue }
            scanned += 1
            let activations = source == .claude
                ? claudeActivations(in: data)
                : geminiActivations(in: data, legacyJSON: entry.url.pathExtension == "json")
            for (id, invocation) in activations {
                guard seen.insert(id).inserted else { continue }
                callsByDay[calendar.startOfDay(for: invocation.date), default: 0] += 1
                var activity = skills[invocation.name]?[invocation.model] ?? ModelActivity(
                    agent: source, model: invocation.model, count: 0, lastUsed: invocation.date
                )
                activity.count += 1
                activity.lastUsed = max(activity.lastUsed, invocation.date)
                skills[invocation.name, default: [:]][invocation.model] = activity
            }
        }
        return ActivityReport(
            scanned: scanned, skipped: files.count - scanned, generatedAt: Date(),
            callsByDay: callsByDay, source: source, skills: skills
        )
    }

    private static func isTranscript(_ url: URL, source: Agent) -> Bool {
        if source == .claude { return url.pathExtension == "jsonl" }
        return url.lastPathComponent.hasPrefix("session-") && ["json", "jsonl"].contains(url.pathExtension)
    }

    static func claudeActivations(in data: Data) -> [String: Invocation] {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        var pending: [String: Invocation] = [:]
        var accepted: [String: Invocation] = [:]

        for line in data.split(separator: 0x0A) {
            guard line.count <= 2 * 1024 * 1024,
                  let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let message = object["message"] as? [String: Any],
                  let parts = message["content"] as? [[String: Any]]
            else { continue }

            if object["type"] as? String == "assistant",
               let model = message["model"] as? String, !model.isEmpty, !model.hasPrefix("<"),
               let timestamp = object["timestamp"] as? String,
               let date = fractional.date(from: timestamp) ?? standard.date(from: timestamp) {
                for part in parts {
                    guard part["type"] as? String == "tool_use", part["name"] as? String == "Skill",
                          let id = part["id"] as? String, !id.isEmpty,
                          let input = part["input"] as? [String: Any],
                          let name = input["skill"] as? String, !name.isEmpty
                    else { continue }
                    pending[id] = Invocation(name: name, model: model, date: date)
                }
            } else if object["type"] as? String == "user" {
                for part in parts {
                    guard part["type"] as? String == "tool_result",
                          let id = part["tool_use_id"] as? String,
                          let invocation = pending.removeValue(forKey: id),
                          part["is_error"] as? Bool != true
                    else { continue }
                    accepted[id] = invocation
                }
            }
        }
        return accepted
    }

    static func geminiActivations(in data: Data, legacyJSON: Bool) -> [String: Invocation] {
        let rows: [[String: Any]]
        if legacyJSON {
            let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            rows = document?["messages"] as? [[String: Any]] ?? []
        } else {
            rows = data.split(separator: 0x0A).compactMap { line in
                guard line.count <= 2 * 1024 * 1024 else { return nil }
                return (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
            }
        }

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let standard = ISO8601DateFormatter()
        var order: [String] = []
        var invocationByMessage: [String: [String: Invocation]] = [:]

        func record(_ row: [String: Any]) {
            guard let id = row["id"] as? String else { return }
            if invocationByMessage[id] == nil { order.append(id) }
            var calls: [String: Invocation] = [:]
            if row["type"] as? String == "gemini",
               let model = row["model"] as? String, !model.isEmpty {
                for call in row["toolCalls"] as? [[String: Any]] ?? [] {
                    guard call["name"] as? String == "activate_skill", call["status"] as? String == "success",
                          let callID = call["id"] as? String, !callID.isEmpty,
                          let args = call["args"] as? [String: Any],
                          let name = args["name"] as? String, !name.isEmpty,
                          let timestamp = (call["timestamp"] ?? row["timestamp"]) as? String,
                          let date = fractional.date(from: timestamp) ?? standard.date(from: timestamp)
                    else { continue }
                    calls[callID] = Invocation(name: name, model: model, date: date)
                }
            }
            invocationByMessage[id] = calls
        }

        for row in rows {
            if let value = row["$set"] as? [String: Any], let snapshot = value["messages"] as? [[String: Any]] {
                order.removeAll()
                invocationByMessage.removeAll()
                snapshot.forEach(record)
            } else if let rewind = row["$rewindTo"] as? String, let index = order.firstIndex(of: rewind) {
                for id in order.suffix(from: index + 1) { invocationByMessage[id] = nil }
                order.removeSubrange((index + 1)...)
            } else if let patch = row["$patch"] as? [String: Any], let removed = patch["removeIds"] as? [String] {
                let ids = Set(removed)
                order.removeAll(where: ids.contains)
                for id in ids { invocationByMessage[id] = nil }
            } else {
                record(row)
            }
        }

        var result: [String: Invocation] = [:]
        for id in order {
            for (call, invocation) in invocationByMessage[id] ?? [:] { result[call] = invocation }
        }
        return result
    }
}
