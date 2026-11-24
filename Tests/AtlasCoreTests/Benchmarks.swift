import Foundation
import Testing
@testable import AtlasCore

/// Scans this Mac's real skill folders. Opt in with `ATLAS_BENCHMARK=1`; it reads but never writes
/// outside a temporary state folder.
struct Benchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_BENCHMARK"] == "1"))
    func scanRealLibrary() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "atlas-bench-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        let library = Library(stateDirectory: state)
        let clock = ContinuousClock()
        var catalog: Catalog?
        let cold = try await clock.measure { catalog = await library.scan(includePluginCache: true) }
        let warm = try await clock.measure { catalog = await library.scan(includePluginCache: true) }
        let skills = catalog?.skills ?? []
        let updates = await clock.measure { _ = await library.updateCandidates(in: skills) }
        print("BENCH updateCandidates=\(updates)")
        let locations = skills.flatMap(\.locations)
        print("BENCH skills=\(skills.count) copies=\(locations.count) issues=\(catalog?.issues.count ?? 0) cold=\(cold) warm=\(warm)")
        print("BENCH split=\(skills.filter { $0.qualifier != nil }.map(\.id))")
        print("BENCH activeVersions=\(skills.filter { $0.hasDifferentPackages && !$0.isCacheOnly }.map(\.id)) versions=\(skills.filter(\.hasDifferentPackages).count) instructionsDiffer=\(skills.filter(\.hasDifferentInstructions).count)")
        for skill in skills.filter(\.hasDifferentPackages).prefix(4) {
            let inventories = skill.activeLocations.compactMap { try? PackageScanner.inventory(of: $0.folder) }
            let paths = inventories.map { Set($0.entries.map(\.path)) }
            let onlyIn = paths.map { $0.subtracting(paths.reduce(Set(paths[0])) { $0.intersection($1) }) }
            print("BENCH diff \(skill.id) instr=\(skill.hasDifferentInstructions) copies=\(skill.activeLocations.map { abbreviate($0.folder.path) }) onlyIn=\(onlyIn.map { $0.sorted().prefix(4) })")
        }
        for issue in catalog?.issues.prefix(10) ?? [] { print("BENCH issue \(issue.kind) \(issue.path ?? "") \(issue.message)") }
        _ = (cold, warm)
    }
}

private extension ContinuousClock {
    func measure(_ work: () async throws -> Void) async rethrows -> Duration {
        let start = now
        try await work()
        return now - start
    }
}
