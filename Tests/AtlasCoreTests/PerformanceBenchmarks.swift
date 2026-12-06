import Foundation
import Testing
@testable import AtlasCore

/// Times the scan, Health, the availability matrix and the activity index on a synthetic library of
/// about 900 skills in a temporary home. Opt in with `ATLAS_BENCHMARK=1`; for numbers that mean
/// something run it optimised:
///
///     ATLAS_BENCHMARK=1 ./scripts/test.sh -c release -Xswiftc -enable-testing --filter PerformanceBenchmarks
///
/// Each line starts with `PERF` so a run is easy to compare with the one before a change.
struct PerformanceBenchmarks {
    static let enabled = ProcessInfo.processInfo.environment["ATLAS_BENCHMARK"] == "1"

    @Test(.enabled(if: PerformanceBenchmarks.enabled))
    func syntheticLibrary() async throws {
        let fixture = try SyntheticLibrary.make()
        defer { try? FileManager.default.removeItem(at: fixture.home) }
        let library = Library(home: fixture.home, stateDirectory: fixture.home.appending(path: "atlas-state"), environment: [:])
        try await Self.measure(library, fixture: fixture)
    }

    /// This Mac's own library, read only (state goes to a temporary folder).
    @Test(.enabled(if: PerformanceBenchmarks.enabled))
    func realLibrary() async throws {
        let state = FileManager.default.temporaryDirectory.appending(path: "atlas-perf-state-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        try await Self.measure(Library(stateDirectory: state), fixture: nil)
    }

    /// Prints the fastest and the median of `runs` runs, because a busy Mac makes single runs noisy.
    static func repeated(_ label: String, runs: Int = 7, _ work: () async throws -> Void) async rethrows {
        var times: [Double] = []
        for _ in 0..<runs { times.append(try await milliseconds(work)) }
        times.sort()
        print(String(format: "PERF %@ min %.1f ms, median %.1f ms (%d runs)", label, times[0], times[times.count / 2], runs))
    }

    static func milliseconds(_ work: () async throws -> Void) async rethrows -> Double {
        let start = ContinuousClock.now
        try await work()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    }

    static func measure(_ library: Library, fixture: SyntheticLibrary?) async throws {
        func once<T>(_ label: String, _ work: () async throws -> T) async rethrows -> T {
            var value: T?
            let ms = try await milliseconds { value = try await work() }
            print(String(format: "PERF %@ %.1f ms", label, ms))
            return value!
        }

        var catalog = await once("scan cold") { await library.scan(includePluginCache: true) }
        print("PERF skills=\(catalog.skills.count) copies=\(catalog.skills.flatMap(\.locations).count) issues=\(catalog.issues.count)")
        await repeated("scan warm") { catalog = await library.scan(includePluginCache: true) }
        if let fixture {
            try "changed \(UUID())\n".write(to: fixture.changedFile, atomically: true, encoding: .utf8)
            await repeated("scan warm after one file changed", runs: 1) { catalog = await library.scan(includePluginCache: true) }
        }

        let report = try await once("health cold") { try await library.health(for: catalog) }
        try await repeated("health warm") { _ = try await library.health(for: catalog) }
        print("PERF health packages=\(report.packageCount) items=\(report.items.count)")

        if let fixture {
            let projects = fixture.projects.enumerated().map { Project(name: "project-\($0.offset)", path: $0.element.path) }
            var projectCatalog: ProjectCatalog?
            await repeated("scan(projects:) \(projects.count) projects", runs: 3) {
                projectCatalog = await library.scan(projects: projects, includePluginCache: true)
            }
            await repeated("availability matrix") { _ = projectCatalog?.availabilityMatrix }
        }

        _ = try await once("activity refresh cold") { try await library.refreshActivity() }
        try await repeated("activity refresh warm") { _ = try await library.refreshActivity() }
        let snapshot = await library.activitySnapshot()
        await repeated("activity summary") { _ = snapshot.summary(for: catalog.skills) }

        await repeated("updateCandidates") { _ = await library.updateCandidates(in: catalog.skills) }
        await repeated("wellKnownUpdateCandidates") { _ = await library.wellKnownUpdateCandidates(in: catalog.skills) }
    }
}

/// A temporary home with skills in several agent roots, links, a plugin cache, large supporting
/// files, `gh skill` metadata, Claude transcripts and a few project folders.
struct SyntheticLibrary {
    let home: URL
    let projects: [URL]
    let changedFile: URL

    static func make(personal: Int = 500, linked: Int = 100, cached: Int = 250, projects projectCount: Int = 5) throws -> SyntheticLibrary {
        let manager = FileManager.default
        let home = manager.temporaryDirectory.resolvingSymlinksInPath().appending(path: "atlas-perf-\(UUID().uuidString)")
        func write(_ text: String, to url: URL) throws {
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: false, encoding: .utf8)
        }
        func skill(_ index: Int, in folder: URL, github: Bool = false) throws {
            let tree = String(repeating: "a", count: 40)
            let ghLines = github ? "metadata:\n  github-repo: https://github.com/octo/skills\n  github-ref: main\n  github-path: skills/gen-\(index)\n  github-tree-sha: \(tree)\n" : ""
            try write("---\nname: gen-skill-\(index)\ndescription: Deploy widget \(index) for author \(index % 40)\n\(ghLines)---\n# Gen \(index)\n\n"
                      + String(repeating: "Use this skill when the task needs widget \(index).\n", count: 40),
                      to: folder.appending(path: "SKILL.md"))
            try write("print('hello \(index)')\n", to: folder.appending(path: "scripts/run.py"))
            try write(String(repeating: "reference text \(index)\n", count: 300), to: folder.appending(path: "references/guide.md"))
        }

        var changed = home
        for index in 0..<personal {
            let root = [".claude/skills", ".agents/skills", ".cursor/skills", ".codex/skills"][index % 4]
            let folder = home.appending(path: "\(root)/gen-skill-\(index)")
            try skill(index, in: folder, github: index % 5 == 0)
            if index == 0 { changed = folder.appending(path: "references/guide.md") }
            // A few large supporting files, as real skills carry fonts, datasets and PDFs.
            if index % 50 == 0 {
                try manager.createDirectory(at: folder.appending(path: "assets"), withIntermediateDirectories: true)
                try Data(repeating: UInt8(index % 251), count: 6 << 20).write(to: folder.appending(path: "assets/data.bin"))
            }
        }
        // Links: personal folders that point at another root's copy.
        for index in 0..<linked {
            let target = home.appending(path: ".claude/skills/gen-skill-\((index * 4) % personal)")
            let link = home.appending(path: ".gemini/skills/gen-skill-\((index * 4) % personal)")
            try manager.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.createSymbolicLink(at: link, withDestinationURL: target)
        }
        // Codex plugin cache: marketplaces with plugins with versions with skills.
        for index in 0..<cached {
            let plugin = home.appending(path: ".codex/plugins/cache/market-\(index % 5)/plugin-\(index / 10)/1.\(index % 3).0/skills/cache-skill-\(index)")
            try skill(10_000 + index, in: plugin)
        }
        var projects: [URL] = []
        for project in 0..<projectCount {
            let root = home.appending(path: "work/project-\(project)")
            for index in 0..<30 { try skill(20_000 + project * 100 + index, in: root.appending(path: ".claude/skills/proj-skill-\(index)")) }
            projects.append(root)
        }
        // Claude transcripts: skill invocations spread over many sessions.
        for session in 0..<60 {
            var lines: [String] = []
            for call in 0..<40 {
                let id = "toolu_\(session)_\(call)"
                let name = "gen-skill-\((session * 7 + call) % personal)"
                lines.append(#"{"type":"assistant","timestamp":"2026-11-1\#(call % 9)T10:00:00.000Z","sessionId":"s\#(session)","cwd":"/tmp/p","message":{"model":"claude-opus-4","content":[{"type":"tool_use","id":"\#(id)","name":"Skill","input":{"skill":"\#(name)"}}]}}"#)
                lines.append(#"{"type":"user","timestamp":"2026-11-1\#(call % 9)T10:00:01.000Z","sessionId":"s\#(session)","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"#)
            }
            try write(lines.joined(separator: "\n") + "\n", to: home.appending(path: ".claude/projects/-tmp-p\(session % 6)/session-\(session).jsonl"))
        }
        return SyntheticLibrary(home: home, projects: projects, changedFile: changed)
    }
}
