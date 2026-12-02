import Foundation

/// Who can start a skill, from the two settings Claude Code reads in SKILL.md:
/// `disable-model-invocation` (Claude won't choose it) and `user-invocable` (it isn't in the / menu).
public enum SkillInvocation: Sendable, Equatable {
    case anyone, personOnly, agentOnly, nobody

    init(disableModelInvocation: Bool, userInvocable: Bool) {
        self = switch (disableModelInvocation, userInvocable) {
        case (false, true): .anyone
        case (true, true): .personOnly
        case (false, false): .agentOnly
        case (true, false): .nobody
        }
    }

    /// YAML booleans, and the same words in quotes.
    static func flag(_ value: Any?) -> Bool? {
        if let value = value as? Bool { return value }
        switch (value as? String)?.lowercased() {
        case "true", "yes": return true
        case "false", "no": return false
        default: return nil
        }
    }
}
