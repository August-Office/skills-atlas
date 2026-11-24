import Foundation

// Activity intelligence lives in Activity/: readers per agent (ClaudeParser, LineParsers,
// WholeFileReaders), the incremental ActivityIndex, ActivitySummary queries and ActivityInsights.
// This file keeps the simpler per-agent report the app's first activity screens use.

public struct ModelActivity: Identifiable, Sendable {
    public var id: String { agent.rawValue + ":" + model }
    public let agent: Agent
    /// "Unknown model" when the log didn't record one.
    public let model: String
    /// Successful activations, observed and inferred.
    public var count: Int
    /// The part of `count` Atlas inferred rather than saw recorded.
    public var inferredCount: Int
    public var lastUsed: Date
}

/// One agent's successful activations, from the activity index.
public struct ActivityReport: Sendable {
    /// Log files or databases Atlas knows about for this agent.
    public let scanned: Int
    /// Files skipped because they were too large or unreadable.
    public let skipped: Int
    public let generatedAt: Date
    public let callsByDay: [Date: Int]
    public var totalCalls: Int { callsByDay.values.reduce(0, +) }
    public let coverage: ActivityCoverage?
    fileprivate let source: Agent
    fileprivate let buckets: [ActivityBucket]

    init(snapshot: ActivitySnapshot, agent: Agent) {
        let coverage = snapshot.coverage[agent]
        self.coverage = coverage
        scanned = coverage.map { $0.files - $0.skipped } ?? 0
        skipped = coverage?.skipped ?? 0
        generatedAt = snapshot.generatedAt
        source = agent
        buckets = snapshot.buckets.filter { $0.key.agent == agent && $0.successes > 0 }
        var days: [Date: Int] = [:]
        for bucket in buckets { days[bucket.key.day, default: 0] += bucket.successes }
        callsByDay = days
    }

    public func activity(for skill: Skill) -> [ModelActivity] {
        var matcher = ActivityMatcher(skills: [skill])
        var models: [String: ModelActivity] = [:]
        for bucket in buckets where matcher.match(bucket.key) != nil {
            let model = bucket.key.model ?? "Unknown model"
            var row = models[model] ?? ModelActivity(agent: source, model: model, count: 0, inferredCount: 0,
                                                     lastUsed: bucket.lastUsed)
            row.count += bucket.successes
            if bucket.key.evidence == .inferred { row.inferredCount += bucket.successes }
            row.lastUsed = max(row.lastUsed, bucket.lastUsed)
            models[model] = row
        }
        return models.values.sorted {
            $0.lastUsed == $1.lastUsed ? $0.model < $1.model : $0.lastUsed > $1.lastUsed
        }
    }
}
