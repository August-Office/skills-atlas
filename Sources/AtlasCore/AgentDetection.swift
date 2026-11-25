import CoreServices
import Foundation

/// Finds an installed app by bundle identifier. Tests pass a stub so results don't depend on the Mac.
public struct ApplicationLookup: Sendable {
    public let find: @Sendable (String) -> URL?

    public init(_ find: @escaping @Sendable (String) -> URL?) {
        self.find = find
    }

    /// Asks Launch Services, which finds the app wherever it's installed.
    public static let system = ApplicationLookup { identifier in
        let urls = LSCopyApplicationURLsForBundleIdentifier(identifier as CFString, nil)?.takeRetainedValue() as? [URL]
        return urls?.first
    }

    /// Finds nothing.
    public static let none = ApplicationLookup { _ in nil }
}

extension Discovery {
    /// The state of one agent on this Mac. `hasSkillFolder` is whether its own install folder exists.
    func state(of definition: AgentDefinition, detected: Bool, hasSkillFolder: Bool) -> AgentState {
        if detected { return hasSkillFolder ? .configured : .installed }
        return definition.support == .custom ? .notDetected : .supported
    }
}
