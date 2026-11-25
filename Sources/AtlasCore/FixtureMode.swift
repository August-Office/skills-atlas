import Foundation

/// Debug-only switch for repeatable screenshots. `ATLAS_SNAPSHOT_FIXTURE` names a folder that holds
/// a fake `home/` (see Tests/Fixtures/SnapshotLibrary). With it set, the app scans only that folder,
/// keeps its state in a scratch folder, reads a frozen clock and refuses every network request.
/// Release builds ignore the variable, so nothing here can change what a person's copy does.
public enum FixtureMode {
    /// The fixture folder, or nil in a normal run.
    public static let root: URL? = {
        #if DEBUG
        ProcessInfo.processInfo.environment["ATLAS_SNAPSHOT_FIXTURE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        nil
        #endif
    }()

    public static var isActive: Bool { root != nil }

    /// The fake home folder the scan reads.
    public static var home: URL? { root?.appending(path: "home", directoryHint: .isDirectory) }

    /// The instant a fixture run treats as now: noon UTC on 15 June 2026.
    public static let frozenNow = Date(timeIntervalSince1970: 1_781_524_800)

    /// Throws when a fixture run reaches for the network.
    public static func requireNetwork() throws {
        if isActive { throw AtlasError("Network access is turned off for snapshot fixtures.") }
    }
}

/// The app's idea of the current time. It is the system clock except in a fixture run.
public enum AtlasClock {
    public static var now: Date { FixtureMode.isActive ? FixtureMode.frozenNow : Date() }

    /// "3 days ago", measured from `now`, so a fixture run reads the same on every day.
    public static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
