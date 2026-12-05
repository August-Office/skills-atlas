import Foundation
import Testing
@testable import AtlasCore

/// Checks this Mac's real skills against GitHub. Opt in with `ATLAS_NETWORK=1`; prints counts only.
struct UpdateRealCheck {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_NETWORK"] == "1"))
    func checkRealLibrary() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "atlas-update-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        let library = Library(stateDirectory: state)
        let catalog = await library.scan()
        let candidates = await library.updateCandidates(in: catalog.skills)
        let repositories = Set(candidates.map { "\($0.reference.owner)/\($0.reference.repo)" })
        let client = GitHubClient()
        let statuses = await UpdateChecker(client: client).check(candidates)
        var counts: [String: Int] = [:]
        for status in statuses {
            let key = switch status.state {
            case .upToDate: "upToDate"
            case .updateAvailable: "updateAvailable"
            case .notFound: "notFound"
            case .failed: "failed"
            case .pinned: "pinned"
            }
            counts[key, default: 0] += 1
        }
        let failures = Set(statuses.compactMap { if case .failed(let reason) = $0.state { reason } else { nil } })
        print("UPDATE candidates=\(candidates.count) repositories=\(repositories.count) \(counts.sorted { $0.key < $1.key })")
        print("UPDATE failures=\(failures.prefix(3)) remaining=\(String(describing: await client.rateLimit?.remaining))")
    }
}
