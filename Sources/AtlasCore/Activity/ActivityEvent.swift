import CryptoKit
import Foundation

/// How strongly a log line shows that a skill was used.
public enum ActivityEvidence: String, Hashable, Sendable, Codable, CaseIterable {
    /// The agent wrote an explicit record of the activation, such as a `Skill` tool call or an injected
    /// `$skill` selection.
    case observed
    /// Atlas worked it out from indirect signs, such as the model reading a `SKILL.md` with a shell
    /// command. Show these separately and label them as inferred.
    case inferred
}

/// Who started the activation.
public enum ActivityTrigger: String, Hashable, Sendable, Codable, CaseIterable {
    /// The model chose the skill.
    case model
    /// The person asked for it, for example by typing `/skill` or `$skill`.
    case user
    /// The agent loaded it into context on its own (Copilot's `context-load`).
    case automatic
}

public enum ActivityOutcome: String, Hashable, Sendable, Codable, CaseIterable {
    case success
    /// The log records that the activation failed.
    case failure
}

/// One skill activation found in a local log. Events never carry prompt text or message content.
public struct ActivityEvent: Hashable, Sendable, Codable {
    /// Stable across repeated and forked transcripts, so the same activation is counted once.
    public let id: String
    public let agent: Agent
    /// The name the agent used, such as `pdf` or `plugin:pdf`.
    public let skillName: String
    /// The skill folder the agent resolved, when the log names it. This is the most reliable way to
    /// match an event to a copy.
    public let skillPath: String?
    public let model: String?
    /// The working directory of the session, when the log records it.
    public let project: String?
    public let sessionID: String?
    public let date: Date
    public let outcome: ActivityOutcome
    public let evidence: ActivityEvidence
    public let trigger: ActivityTrigger

    public init(id: String, agent: Agent, skillName: String, skillPath: String? = nil, model: String? = nil,
                project: String? = nil, sessionID: String? = nil, date: Date, outcome: ActivityOutcome = .success,
                evidence: ActivityEvidence = .observed, trigger: ActivityTrigger = .model) {
        self.id = id
        self.agent = agent
        self.skillName = skillName
        self.skillPath = skillPath.map(ActivityEvent.folderPath)
        self.model = model.flatMap { $0.isEmpty ? nil : $0 }
        self.project = project.flatMap { $0.isEmpty ? nil : $0 }
        self.sessionID = sessionID
        self.date = date
        self.outcome = outcome
        self.evidence = evidence
        self.trigger = trigger
    }

    /// A short digest of `id`, which is what the index stores.
    var storageKey: String { Self.digest(agent.rawValue + "\u{0}" + id) }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Turns `…/name/SKILL.md` into `…/name` and tidies the path.
    static func folderPath(_ path: String) -> String {
        var url = URL(fileURLWithPath: path)
        if url.lastPathComponent.caseInsensitiveCompare("SKILL.md") == .orderedSame { url.deleteLastPathComponent() }
        return url.standardizedFileURL.path
    }
}

/// What a source's log format is known from.
public enum ActivityFormatBasis: String, Sendable {
    /// Checked against files a shipped build wrote on a real Mac.
    case verifiedLocally
    /// Read from the agent's source code or published schema, but not seen in real files yet.
    case documentedOnly
    /// The log location or shape is not confirmed. Atlas reads it defensively.
    case unverified
}

extension ActivitySource {
    /// How Atlas knows this format. See docs/research/activity-and-discovery.md.
    public var formatBasis: ActivityFormatBasis {
        switch self {
        case .claudeTranscripts, .codexRollouts: .verifiedLocally
        case .geminiSessions, .openCodeDatabase, .qwenTranscripts: .documentedOnly
        case .copilotSessions: .unverified
        }
    }

    /// Whether this source records only explicit activations, or also needs inference.
    public var recordsModelChoices: Bool { self != .codexRollouts }
}

enum ActivityDates {
    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    nonisolated(unsafe) private static let standard = ISO8601DateFormatter()
    private static let lock = NSLock()

    static func parse(_ value: Any?) -> Date? {
        switch value {
        case let text as String:
            return lock.withLock { fractional.date(from: text) ?? standard.date(from: text) }
        case let number as NSNumber:
            // Epoch seconds or milliseconds.
            let raw = number.doubleValue
            guard raw > 0 else { return nil }
            return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1000 : raw)
        default:
            return nil
        }
    }
}
