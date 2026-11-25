import Foundation
import Testing
@testable import AtlasCore

/// Runs the health report on this Mac's real skill folders. Opt in with `ATLAS_HEALTH_REAL=1`.
/// It only reads, keeps Atlas state in a temporary folder, and prints aggregate counts: never
/// skill names, paths or contents.
struct HealthRealLibraryTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_HEALTH_REAL"] == "1"))
    func realLibraryAggregates() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "atlas-health-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        let library = Library(stateDirectory: state)
        let catalog = await library.scan(includePluginCache: true)
        let clock = ContinuousClock()
        let start = clock.now
        let report = try await library.health(for: catalog)
        let cold = clock.now - start
        let warmStart = clock.now
        let again = try await library.health(for: catalog)
        let warm = clock.now - warmStart
        #expect(again.cachedPackageCount == again.packageCount)

        print("HEALTH skills=\(catalog.skills.count) packages=\(report.packageCount) cold=\(cold) warm=\(warm)")
        for kind in Set(report.items.map(\.kind)).sorted(by: { $0.rawValue < $1.rawValue }) {
            let items = report.items(of: kind)
            let severities = items.reduce(into: [FindingSeverity: Int]()) { $0[$1.severity, default: 0] += 1 }
            print("HEALTH item \(kind.rawValue)=\(items.count) \(severities.sorted { $0.key < $1.key }.map { "\($0.key.title)=\($0.value)" })")
        }
        // Count each package once.
        var seen: Set<String> = []
        var rules: [String: Int] = [:]
        for skill in catalog.skills {
            for location in skill.activeLocations {
                guard seen.insert(location.fingerprint ?? location.id).inserted else { continue }
                for finding in report.locationFindings[location.id] ?? [] {
                    rules["\(finding.rule.rawValue) [\(finding.severity.title)]", default: 0] += 1
                }
            }
        }
        for (rule, count) in rules.sorted(by: { $0.key < $1.key }) { print("HEALTH rule \(rule)=\(count)") }
    }
}
