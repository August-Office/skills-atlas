import Foundation

/// What Atlas remembers about the Welcome Tour, saved in the app's preferences.
public enum WelcomeTourRecord: String, Sendable {
    /// Opened and not finished yet, so it opens again next time.
    case pending
    /// Finished or skipped.
    case seen

    /// Whether the tour opens on its own at launch: once for everyone, on a first launch or after an
    /// update from a version without it. `isAutomated` is a screenshot or timing run.
    public static func opensAtLaunch(saved: Self?, isAutomated: Bool) -> Bool {
        !isAutomated && saved != .seen
    }
}
