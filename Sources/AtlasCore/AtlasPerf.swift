import Foundation
import OSLog

/// Timing for launch and background passes. Off unless `ATLAS_PERF=1` is set, so release builds
/// pay one cached boolean check. Lines go to stderr and to the `perf` log category.
public enum AtlasPerf {
    public static let enabled = ProcessInfo.processInfo.environment["ATLAS_PERF"] == "1"
    private static let log = Logger(subsystem: "com.augustoffice.SkillsAtlas", category: "perf")
    /// Taken the first time anything touches this type, which the app does in `init`.
    public static let launch = ContinuousClock.now

    public static func mark(_ label: @autoclosure () -> String) {
        guard enabled else { return }
        let text = "[perf +\(format(ContinuousClock.now - launch))] \(label())"
        log.notice("\(text, privacy: .public)")
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    /// Runs `body` and logs how long it took.
    public static func measure<T>(_ label: @autoclosure () -> String, _ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let start = ContinuousClock.now
        defer { mark("\(label()) took \(format(ContinuousClock.now - start))") }
        return try body()
    }

    public static func measure<T>(
        _ label: @autoclosure () -> String, isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        guard enabled else { return try await body() }
        let start = ContinuousClock.now
        defer { mark("\(label()) took \(format(ContinuousClock.now - start))") }
        return try await body()
    }

    static func format(_ duration: Duration) -> String {
        let ms = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        return String(format: "%.1f ms", ms)
    }
}
