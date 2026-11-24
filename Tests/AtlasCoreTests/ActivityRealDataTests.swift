import Foundation
import Testing
@testable import AtlasCore

/// Reads this Mac's real agent logs read-only and prints counts only: never names, paths, projects or
/// content. Run with `ATLAS_REAL_ACTIVITY=1 ./scripts/test.sh -c release --filter ActivityRealData`.
struct ActivityRealDataTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_REAL_ACTIVITY"] == "1"))
    func scansRealHistoryWithoutWriting() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "atlas-real-activity-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        let library = Library(stateDirectory: state)

        let clock = ContinuousClock()
        var snapshot: ActivitySnapshot?
        let cold = try await clock.measure { snapshot = try await library.refreshActivity() }
        let warm = try await clock.measure { _ = try await library.refreshActivity() }
        let result = try #require(snapshot)
        let skills = await library.scan().skills
        let summary = result.summary(for: skills)

        print("activity cold \(cold), warm \(warm)")
        for agent in Library.activityAgents {
            guard let coverage = result.coverage[agent] else { continue }
            let buckets = result.buckets.filter { $0.key.agent == agent }
            func sum(_ filter: (ActivityBucket) -> Bool, _ value: (ActivityBucket) -> Int) -> Int {
                buckets.filter(filter).map(value).reduce(0, +)
            }
            print("""
                \(agent.rawValue): found=\(coverage.foundHistory) files=\(coverage.files) read=\(coverage.filesRead) \
                tooLarge=\(coverage.skippedTooLarge) unreadable=\(coverage.unreadable) malformed=\(coverage.malformedLines) \
                oversizedLines=\(coverage.oversizedLines) busy=\(coverage.busy) \
                observed=\(sum({ $0.key.evidence == .observed }, \.successes)) \
                inferred=\(sum({ $0.key.evidence == .inferred }, \.successes)) \
                failures=\(sum({ _ in true }, \.failures)) user=\(sum({ $0.key.trigger == .user }, \.successes)) \
                withPath=\(sum({ $0.key.skillPath != nil }, \.total)) withModel=\(sum({ $0.key.model != nil }, \.total)) \
                withProject=\(sum({ $0.key.project != nil }, \.total))
                """)
        }
        let confidence = Dictionary(grouping: summary.usage.values, by: \.confidence).mapValues(\.count)
        print("matched skills=\(summary.usage.count) unmatched names=\(summary.unmatched.count) " +
              "byPath=\(confidence[.path] ?? 0) byInvocation=\(confidence[.invocationName] ?? 0) " +
              "byName=\(confidence[.name] ?? 0) ambiguous=\(confidence[.ambiguousName] ?? 0) " +
              "noObserved=\(summary.skillsWithoutObservedUsage.count) of \(skills.count)")
        let unmatchedPaths = Set(result.buckets.compactMap { bucket -> String? in
            let matched = summary.unmatched.contains { $0.agent == bucket.key.agent && $0.name == bucket.key.skillName }
            return matched ? bucket.key.skillPath : nil
        })
        print("unmatched: inferred=\(summary.unmatched.filter { $0.counts.inferred > 0 }.count) " +
              "observed=\(summary.unmatched.filter { $0.counts.observed > 0 }.count) " +
              "pluginCachePaths=\(unmatchedPaths.filter { $0.contains("/plugins/cache/") }.count) " +
              "existingPaths=\(unmatchedPaths.filter { FileManager.default.fileExists(atPath: $0) }.count) of \(unmatchedPaths.count)")
        #expect(!FileManager.default.fileExists(atPath: state.appending(path: "activity.json").path))
    }
}
