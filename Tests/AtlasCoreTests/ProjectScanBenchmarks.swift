import Foundation
import Testing
@testable import AtlasCore

struct ProjectScanBenchmarks {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_PROJECT_BENCHMARK"] == "1"))
    func projectScans() async throws {
        for count in [1, 10, 100] {
            let fixture = try ProjectFixture()
            defer { fixture.cleanUp() }
            let project = Project(name: "Mono", path: try fixture.folder("mono").path)
            for index in 0..<count {
                let root = index == 0 ? "mono" : "mono/p\(index)"
                try fixture.makeSkill(at: "\(root)/.claude/skills/example", body: "Scope \(index)")
            }
            for pass in ["cold", "warm"] {
                let start = ContinuousClock.now
                let result = await fixture.library.scan(projects: [project])
                print("PROJECT scopes=\(count) \(pass) \(ContinuousClock.now - start)")
                #expect(result.scopes.count == count)
                #expect(result.skills.flatMap(\.locations).count == count)
                #expect(result.issues.isEmpty)
            }
        }
    }
}
