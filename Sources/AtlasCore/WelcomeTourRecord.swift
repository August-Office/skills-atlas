import Foundation

/// What Atlas remembers about the Welcome Tour, saved in the app's preferences.
public enum WelcomeTourRecord: String, Sendable {
    /// Opened on a first launch and not finished yet, so it opens again next time.
    case pending
    /// Finished or skipped.
    case seen

    /// Whether the tour opens on its own at launch. Someone updating from a version without the tour
    /// has saved state and no record, and isn't new. `isAutomated` is a screenshot or timing run.
    public static func opensAtLaunch(saved: Self?, hasSavedState: Bool, isAutomated: Bool) -> Bool {
        guard !isAutomated else { return false }
        return switch saved {
        case .seen: false
        case .pending: true
        case nil: !hasSavedState
        }
    }
}

extension Library {
    /// Whether Atlas has kept anything for this library before, such as `catalog.json`. A scan writes
    /// there, so on a first launch this is only false until the first one.
    nonisolated public var hasSavedState: Bool {
        let contents = try? FileManager.default.contentsOfDirectory(at: stateDirectory, includingPropertiesForKeys: nil,
                                                                    options: .skipsHiddenFiles)
        return contents?.isEmpty == false
    }
}
