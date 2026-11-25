import Foundation

/// Everything Atlas has counted, as aggregates.
public struct ActivitySnapshot: Sendable {
    public let buckets: [ActivityBucket]
    public let coverage: [Agent: ActivityCoverage]
    /// True when counts are saved to disk because the person turned that on.
    public let isPersistent: Bool
    public let generatedAt = AtlasClock.now

    /// Agents whose history Atlas found and read at least once.
    public var scannedAgents: Set<Agent> {
        Set(coverage.values.filter { $0.foundHistory && $0.refreshedAt != nil }.map(\.agent))
    }

    public func summary(for skills: [Skill]) -> ActivitySummary {
        ActivitySummary(snapshot: self, skills: skills)
    }
}

/// How sure Atlas is that an event belongs to a library skill. Higher is better.
public enum ActivityMatchConfidence: Int, Comparable, Sendable {
    /// The name matches more than one skill in the library, so each of them is credited.
    case ambiguousName
    /// The name matches a copy the agent reads.
    case name
    /// Claude's namespace-aware invocation name, such as `anthropic-skills:pdf`, matches a copy.
    case invocationName
    /// The log names the skill's folder.
    case path

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Matches logged skill names and folders to library skills.
struct ActivityMatcher {
    private var byPath: [String: String] = [:]
    private var byInvocation: [String: Set<String>] = [:]
    private var byName: [Agent: [String: Set<String>]] = [:]
    private var resolved: [String: String] = [:]

    init(skills: [Skill]) {
        for skill in skills {
            for location in skill.locations {
                for folder in [location.folder, location.resolvedFolder] {
                    byPath[folder.standardizedFileURL.path] = skill.id
                }
                guard location.scope != .cache else { continue }
                if location.agents.contains(.claude), let name = location.activityName {
                    byInvocation[name, default: []].insert(skill.id)
                }
                for agent in location.agents {
                    for name in Set([location.manifest.name, location.folder.lastPathComponent]) {
                        byName[agent, default: [:]][name, default: []].insert(skill.id)
                    }
                }
            }
        }
    }

    mutating func match(_ key: ActivityBucket.Key) -> (ids: [String], confidence: ActivityMatchConfidence)? {
        if let path = key.skillPath {
            if let id = byPath[path] { return ([id], .path) }
            let real = resolved[path] ?? URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            resolved[path] = real
            if let id = byPath[real] { return ([id], .path) }
        }
        if key.agent == .claude, let ids = byInvocation[key.skillName], !ids.isEmpty {
            return (ids.sorted(), ids.count == 1 ? .invocationName : .ambiguousName)
        }
        guard let ids = byName[key.agent]?[key.skillName], !ids.isEmpty else { return nil }
        return (ids.sorted(), ids.count == 1 ? .name : .ambiguousName)
    }
}

/// Answers the questions the activity screens ask. Observed and inferred counts are always kept
/// apart; "used" in rankings means observed unless a query says otherwise.
public struct ActivitySummary: Sendable {
    public struct Counts: Hashable, Sendable {
        /// Successful activations with an explicit record.
        public var observed = 0
        /// Activations the log records as failed.
        public var failures = 0
        /// Uses Atlas inferred, such as a model reading `SKILL.md`.
        public var inferred = 0
        public var firstUsed: Date?
        public var lastUsed: Date?

        mutating func add(_ bucket: ActivityBucket) {
            switch bucket.key.evidence {
            case .observed: observed += bucket.successes
            case .inferred: inferred += bucket.successes
            }
            failures += bucket.failures
            firstUsed = min(firstUsed ?? bucket.firstUsed, bucket.firstUsed)
            lastUsed = max(lastUsed ?? bucket.lastUsed, bucket.lastUsed)
        }
    }

    public struct SkillUsage: Identifiable, Hashable, Sendable {
        /// The skill's ID.
        public let id: String
        public var counts = Counts()
        /// The weakest match among the events credited to this skill.
        public var confidence: ActivityMatchConfidence
        public var agents: Set<Agent> = []
        public var userTriggered = 0
    }

    public struct Breakdown: Identifiable, Hashable, Sendable {
        /// The agent's raw value, the model, or the project path. Empty when the log didn't record it.
        public let id: String
        public var counts = Counts()
        public var isUnknown: Bool { id.isEmpty }
    }

    public struct Day: Identifiable, Hashable, Sendable {
        public var id: Date { day }
        public let day: Date
        public var counts = Counts()
    }

    public struct Unmatched: Identifiable, Hashable, Sendable {
        public var id: String { agent.rawValue + ":" + name }
        public let name: String
        public let agent: Agent
        public var counts = Counts()
    }

    public enum Dimension: Sendable {
        case agent, model, project
    }

    public struct Detail: Sendable {
        public let usage: SkillUsage?
        public let byAgent: [Breakdown]
        public let byModel: [Breakdown]
        public let byProject: [Breakdown]
        public let daily: [Day]
    }

    /// Wording for a skill without observed activations. Absence of evidence isn't proof of non-use.
    public static let noObservedUsageLabel = "No observed usage in available history"

    public let coverage: [Agent: ActivityCoverage]
    public let scannedAgents: Set<Agent>
    public let usage: [String: SkillUsage]
    public let unmatched: [Unmatched]
    private let buckets: [ActivityBucket]
    private let credited: [(skill: String, bucket: ActivityBucket)]
    private let skillAgents: [String: Set<Agent>]

    init(snapshot: ActivitySnapshot, skills: [Skill]) {
        coverage = snapshot.coverage
        scannedAgents = snapshot.scannedAgents
        buckets = snapshot.buckets
        var matcher = ActivityMatcher(skills: skills)
        var usage: [String: SkillUsage] = [:]
        var credited: [(String, ActivityBucket)] = []
        var unmatched: [String: Unmatched] = [:]
        for bucket in snapshot.buckets {
            guard let match = matcher.match(bucket.key) else {
                let key = bucket.key.agent.rawValue + ":" + bucket.key.skillName
                var entry = unmatched[key] ?? Unmatched(name: bucket.key.skillName, agent: bucket.key.agent)
                entry.counts.add(bucket)
                unmatched[key] = entry
                continue
            }
            for id in match.ids {
                var entry = usage[id] ?? SkillUsage(id: id, confidence: match.confidence)
                entry.counts.add(bucket)
                entry.confidence = min(entry.confidence, match.confidence)
                entry.agents.insert(bucket.key.agent)
                if bucket.key.trigger == .user { entry.userTriggered += bucket.successes }
                usage[id] = entry
                credited.append((id, bucket))
            }
        }
        self.usage = usage
        self.credited = credited
        self.unmatched = unmatched.values.sorted { ($0.counts.lastUsed ?? .distantPast) > ($1.counts.lastUsed ?? .distantPast) }
        skillAgents = Dictionary(skills.map { ($0.id, Set($0.activeLocations.flatMap(\.agents))) },
                                 uniquingKeysWith: { $0.union($1) })
    }

    /// Skills ranked by observed successful activations. Inferred uses count only when asked.
    public func mostUsed(limit: Int = 10, includingInferred: Bool = false) -> [SkillUsage] {
        func score(_ usage: SkillUsage) -> Int { usage.counts.observed + (includingInferred ? usage.counts.inferred : 0) }
        return usage.values.filter { score($0) > 0 }.sorted {
            score($0) == score($1) ? ($0.counts.lastUsed ?? .distantPast) > ($1.counts.lastUsed ?? .distantPast) : score($0) > score($1)
        }.prefix(limit).map { $0 }
    }

    /// Skills by their latest activation of any kind, newest first.
    public func recentlyUsed(limit: Int = 10) -> [SkillUsage] {
        usage.values.filter { $0.counts.lastUsed != nil }
            .sorted { ($0.counts.lastUsed ?? .distantPast, $1.id) > ($1.counts.lastUsed ?? .distantPast, $0.id) }
            .prefix(limit).map { $0 }
    }

    /// IDs of skills with no observed activation, among those an agent whose history Atlas read can
    /// load. Show them as `noObservedUsageLabel`, never as "unused".
    public var skillsWithoutObservedUsage: [String] {
        skillAgents.filter { id, agents in
            !agents.isDisjoint(with: scannedAgents) && (usage[id]?.counts.observed ?? 0) == 0
        }.keys.sorted()
    }

    /// Skills with at least one recorded failure, most failures first.
    public var failedActivations: [SkillUsage] {
        usage.values.filter { $0.counts.failures > 0 }
            .sorted { $0.counts.failures == $1.counts.failures ? $0.id < $1.id : $0.counts.failures > $1.counts.failures }
    }

    /// Activity split by agent, model or project, for one skill or for everything Atlas counted,
    /// optionally on one local calendar day (a `Day.day` value).
    public func breakdown(by dimension: Dimension, skill: String? = nil, day: Date? = nil) -> [Breakdown] {
        var rows: [String: Breakdown] = [:]
        for bucket in selected(skill) where day == nil || bucket.key.day == day {
            let id = switch dimension {
            case .agent: bucket.key.agent.rawValue
            case .model: bucket.key.model ?? ""
            case .project: bucket.key.project ?? ""
            }
            rows[id, default: Breakdown(id: id)].counts.add(bucket)
        }
        return rows.values.sorted {
            let lhs = $0.counts.observed + $0.counts.inferred, rhs = $1.counts.observed + $1.counts.inferred
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }
    }

    /// Activity per local calendar day, oldest first.
    public func daily(skill: String? = nil) -> [Day] {
        var days: [Date: Day] = [:]
        for bucket in selected(skill) {
            days[bucket.key.day, default: Day(day: bucket.key.day)].counts.add(bucket)
        }
        return days.values.sorted { $0.day < $1.day }
    }

    public func details(for skill: String) -> Detail {
        Detail(usage: usage[skill], byAgent: breakdown(by: .agent, skill: skill), byModel: breakdown(by: .model, skill: skill),
               byProject: breakdown(by: .project, skill: skill), daily: daily(skill: skill))
    }

    /// Totals across everything Atlas counted, matched to a library skill or not.
    public var totals: Counts {
        var counts = Counts()
        buckets.forEach { counts.add($0) }
        return counts
    }

    private func selected(_ skill: String?) -> [ActivityBucket] {
        guard let skill else { return buckets }
        return credited.filter { $0.skill == skill }.map(\.bucket)
    }
}
