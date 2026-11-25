import Foundation

/// Where one agent's activity logs live on this Mac.
struct ActivityLocation: Sendable {
    var agent: Agent
    var source: ActivitySource
    /// Folders to walk, or database files for OpenCode.
    var roots: [URL]
    /// Gemini project slugs mapped to their folders.
    var projectFolders: [String: String] = [:]
}

/// Counts for one skill × agent × model × project × day × evidence × trigger. This is all Atlas keeps:
/// no prompt text, message content or per-event record.
public struct ActivityBucket: Hashable, Sendable, Codable {
    public struct Key: Hashable, Sendable, Codable {
        public var skillName: String
        public var skillPath: String?
        public var agent: Agent
        public var model: String?
        public var project: String?
        /// Start of the local calendar day.
        public var day: Date
        public var evidence: ActivityEvidence
        public var trigger: ActivityTrigger
    }

    public var key: Key
    public var successes: Int
    public var failures: Int
    public var firstUsed: Date
    public var lastUsed: Date

    public var total: Int { successes + failures }
}

/// What Atlas could and couldn't read for one agent in the last refresh.
public struct ActivityCoverage: Sendable, Codable, Hashable {
    public var agent: Agent
    public var source: ActivitySource
    /// False when none of the agent's log folders or databases exist.
    public var foundHistory = false
    /// Log files or databases Atlas knows about.
    public var files = 0
    /// Files read in the last refresh because they were new or changed.
    public var filesRead = 0
    /// Files over the size limit, which Atlas skips.
    public var skippedTooLarge = 0
    public var unreadable = 0
    public var malformedLines = 0
    public var oversizedLines = 0
    /// The OpenCode database was locked; try again later.
    public var busy = false
    public var refreshedAt: Date?

    public var skipped: Int { skippedTooLarge + unreadable }
}

/// The incremental store behind activity. It remembers how far it read each file, so a rescan reads
/// only new data, and deduplicates events across repeated or forked transcripts.
///
/// Nothing is written to disk unless persistence is turned on. The presence of the store file is the
/// record of consent: turning persistence off deletes it.
actor ActivityIndex {
    static let defaultMaxFileSize: UInt64 = 64 << 20
    static let storeVersion = 1

    struct Cursor: Codable {
        var agent: Agent
        var size: UInt64
        var modified: Date
        var inode: UInt64
        var offset: UInt64
        var state: Data?
        /// For files read whole: the events this file contributed, so a re-read can replace them.
        var owned: [String: Owned]?
    }

    struct Owned: Codable {
        var key: ActivityBucket.Key
        var outcome: ActivityOutcome
    }

    struct Store: Codable {
        var version = ActivityIndex.storeVersion
        var buckets: [ActivityBucket] = []
        var seen: Set<String> = []
        var cursors: [String: Cursor] = [:]
        var coverage: [String: ActivityCoverage] = [:]
    }

    let file: URL
    let maxFileSize: UInt64
    private var loaded = false
    private var persistent = false
    private var buckets: [ActivityBucket.Key: ActivityBucket] = [:]
    private var seen: Set<String> = []
    private var cursors: [String: Cursor] = [:]
    private var coverage: [Agent: ActivityCoverage] = [:]
    private let calendar = Calendar.current

    init(file: URL, maxFileSize: UInt64 = ActivityIndex.defaultMaxFileSize) {
        self.file = file
        self.maxFileSize = maxFileSize
    }

    var isPersistent: Bool {
        loadIfNeeded()
        return persistent
    }

    func setPersistent(_ enabled: Bool) throws {
        loadIfNeeded()
        persistent = enabled
        if enabled {
            try save()
        } else if exists(file) {
            try FileManager.default.removeItem(at: file)
        }
    }

    /// Forgets every count and cursor and deletes the store file.
    func clear() throws {
        loadIfNeeded()
        buckets.removeAll()
        seen.removeAll()
        cursors.removeAll()
        coverage.removeAll()
        if exists(file) { try FileManager.default.removeItem(at: file) }
        if persistent { try save() }
    }

    /// How far the index has read a file, for tests.
    func cursorOffset(_ path: String) -> UInt64? { cursors[path]?.offset }

    func snapshot() -> ActivitySnapshot {
        loadIfNeeded()
        return ActivitySnapshot(buckets: Array(buckets.values), coverage: coverage, isPersistent: persistent)
    }

    @discardableResult
    func refresh(_ locations: [ActivityLocation]) throws -> ActivitySnapshot {
        loadIfNeeded()
        for location in locations {
            refresh(location)
        }
        if persistent { try save() }
        return snapshot()
    }

    // MARK: - Reading

    private func refresh(_ location: ActivityLocation) {
        var report = ActivityCoverage(agent: location.agent, source: location.source)
        report.foundHistory = location.roots.contains(where: exists)
        let files = Self.files(for: location)
        report.files = files.count
        let present = Set(files.map(\.path))

        for url in files {
            guard let signature = Self.signature(url, source: location.source) else {
                report.unreadable += 1
                continue
            }
            if signature.size > maxFileSize {
                report.skippedTooLarge += 1
                continue
            }
            let key = url.path
            let previous = cursors[key]
            // Saved dates go through seconds-since-1970 and can lose the last bit, so allow a microsecond.
            if let previous, previous.size == signature.size,
               abs(previous.modified.timeIntervalSince(signature.modified)) < 0.000_001,
               previous.inode == signature.inode {
                continue
            }
            report.filesRead += 1
            do {
                switch location.source {
                case .geminiSessions, .openCodeDatabase:
                    try readWhole(url, location: location, signature: signature, previous: previous, report: &report)
                default:
                    try readAppended(url, location: location, signature: signature, previous: previous, report: &report)
                }
            } catch {
                report.unreadable += 1
            }
        }

        // Files that disappeared keep their counts (history outlives retention), but not their cursors.
        for (path, cursor) in cursors where cursor.agent == location.agent && !present.contains(path) {
            cursors[path] = nil
        }
        report.refreshedAt = Date()
        coverage[location.agent] = report
    }

    private func readAppended(_ url: URL, location: ActivityLocation, signature: Signature, previous: Cursor?,
                              report: inout ActivityCoverage) throws {
        let continues = previous.map { $0.inode == signature.inode && $0.offset <= signature.size } ?? false
        let offset = continues ? previous?.offset ?? 0 : 0
        let state = continues ? previous?.state : nil
        let context = ParseContext(agent: location.agent, file: url)
        var events: [ActivityEvent] = []
        var malformed = 0

        func run<Parser: ActivityLineParser>(_ type: Parser.Type) throws -> (LineReader.Result, Data?) {
            var parser = state.flatMap { try? JSONDecoder().decode(Parser.self, from: $0) } ?? Parser()
            let result = try LineReader.read(url, from: offset) { line in
                if !parser.consume(line, context: context, emit: { events.append($0) }) { malformed += 1 }
            }
            parser.finish(context: context) { events.append($0) }
            return (result, try? JSONEncoder().encode(parser))
        }

        let (result, newState): (LineReader.Result, Data?) = switch location.source {
        case .claudeTranscripts: try run(ClaudeParser.self)
        case .codexRollouts: try run(CodexParser.self)
        case .copilotSessions: try run(CopilotParser.self)
        case .qwenTranscripts: try run(QwenParser.self)
        case .geminiSessions, .openCodeDatabase: (LineReader.Result(end: 0), nil)
        }
        report.malformedLines += malformed
        report.oversizedLines += result.oversizedLines
        for event in events { add(event) }
        cursors[url.path] = Cursor(agent: location.agent, size: signature.size, modified: signature.modified,
                                   inode: signature.inode, offset: result.end, state: newState)
    }

    private func readWhole(_ url: URL, location: ActivityLocation, signature: Signature, previous: Cursor?,
                           report: inout ActivityCoverage) throws {
        let events: [ActivityEvent]
        switch location.source {
        case .openCodeDatabase:
            let output = try OpenCodeReader.read(url, agent: location.agent)
            if output.busy {
                // Keep the old cursor so the next refresh tries again.
                report.busy = true
                return
            }
            events = output.events
        default:
            let slug = Self.geminiSlug(of: url, roots: location.roots)
            let context = ParseContext(agent: location.agent, file: url,
                                       project: slug.flatMap { location.projectFolders[$0] })
            let output = try GeminiReader.read(url, context: context)
            report.malformedLines += output.malformed
            report.oversizedLines += output.oversized
            events = output.events
        }

        var owned = previous?.owned ?? [:]
        let current = Dictionary(events.map { ($0.storageKey, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, record) in owned {
            if let event = current[id], event.outcome == record.outcome, bucketKey(for: event) == record.key {
                continue
            }
            remove(record)
            seen.remove(id)
            owned[id] = nil
        }
        for (id, event) in current where owned[id] == nil {
            guard add(event) else { continue }
            owned[id] = Owned(key: bucketKey(for: event), outcome: event.outcome)
        }
        cursors[url.path] = Cursor(agent: location.agent, size: signature.size, modified: signature.modified,
                                   inode: signature.inode, offset: signature.size, state: nil, owned: owned)
    }

    // MARK: - Aggregates

    private func bucketKey(for event: ActivityEvent) -> ActivityBucket.Key {
        ActivityBucket.Key(skillName: event.skillName, skillPath: event.skillPath, agent: event.agent, model: event.model,
                           project: event.project, day: calendar.startOfDay(for: event.date),
                           evidence: event.evidence, trigger: event.trigger)
    }

    /// Adds an event unless it was already counted. Returns whether it was added.
    @discardableResult
    func add(_ event: ActivityEvent) -> Bool {
        guard seen.insert(event.storageKey).inserted else { return false }
        let key = bucketKey(for: event)
        var bucket = buckets[key] ?? ActivityBucket(key: key, successes: 0, failures: 0,
                                                    firstUsed: event.date, lastUsed: event.date)
        if event.outcome == .success { bucket.successes += 1 } else { bucket.failures += 1 }
        bucket.firstUsed = min(bucket.firstUsed, event.date)
        bucket.lastUsed = max(bucket.lastUsed, event.date)
        buckets[key] = bucket
        return true
    }

    private func remove(_ record: Owned) {
        guard var bucket = buckets[record.key] else { return }
        if record.outcome == .success { bucket.successes -= 1 } else { bucket.failures -= 1 }
        buckets[record.key] = bucket.total > 0 ? bucket : nil
    }

    // MARK: - Files

    struct Signature: Equatable {
        var size: UInt64
        var modified: Date
        var inode: UInt64
    }

    static func signature(_ url: URL, source: ActivitySource) -> Signature? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.uint64Value
        else { return nil }
        var modified = attributes[.modificationDate] as? Date ?? .distantPast
        var total = size
        if source == .openCodeDatabase,
           let wal = try? FileManager.default.attributesOfItem(atPath: url.path + "-wal") {
            // Recent writes may live only in the write-ahead log.
            total += (wal[.size] as? NSNumber)?.uint64Value ?? 0
            modified = max(modified, wal[.modificationDate] as? Date ?? .distantPast)
        }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return Signature(size: source == .openCodeDatabase ? total : size, modified: modified, inode: inode)
    }

    static func files(for location: ActivityLocation) -> [URL] {
        if location.source == .openCodeDatabase {
            return location.roots.flatMap { root -> [URL] in
                if root.pathExtension == "db" { return exists(root) ? [root] : [] }
                return children(root).filter { url in
                    let name = url.lastPathComponent
                    return url.pathExtension == "db" && (name == "opencode.db" || name.hasPrefix("opencode-"))
                }
            }
        }
        var found: [URL] = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for root in location.roots {
            var folders = [(root, 0)]
            while let (folder, depth) = folders.popLast() {
                for url in children(folder) {
                    guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink == false else { continue }
                    if values.isDirectory == true {
                        if depth < 8 { folders.append((url, depth + 1)) }
                    } else if values.isRegularFile == true, isLog(url, relativeTo: root, source: location.source) {
                        found.append(url)
                    }
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func isLog(_ url: URL, relativeTo root: URL, source: ActivitySource) -> Bool {
        let name = url.lastPathComponent
        let components = url.pathComponents.dropFirst(root.pathComponents.count)
        switch source {
        case .claudeTranscripts:
            return url.pathExtension == "jsonl"
        case .geminiSessions:
            return components.contains("chats") && ["json", "jsonl"].contains(url.pathExtension)
        case .codexRollouts:
            return name.hasPrefix("rollout-") && url.pathExtension == "jsonl"
        case .copilotSessions:
            return name == "events.jsonl"
        case .qwenTranscripts:
            return components.contains("chats") && url.pathExtension == "jsonl"
        case .openCodeDatabase:
            return false
        }
    }

    private static func geminiSlug(of url: URL, roots: [URL]) -> String? {
        for root in roots where url.path.hasPrefix(root.path + "/") {
            return url.pathComponents.dropFirst(root.pathComponents.count).first
        }
        return nil
    }

    // MARK: - Storage

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = readSmallFile(file, limit: 256 << 20),
              let store = try? Self.decoder.decode(Store.self, from: data),
              store.version == Self.storeVersion
        else { return }
        persistent = true
        buckets = Dictionary(store.buckets.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        seen = store.seen
        cursors = store.cursors
        for (id, value) in store.coverage { coverage[Agent(id)] = value }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }

    private func save() throws {
        let store = Store(buckets: Array(buckets.values), seen: seen, cursors: cursors,
                          coverage: Dictionary(uniqueKeysWithValues: coverage.map { ($0.key.rawValue, $0.value) }))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        let data = try encoder.encode(store)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
