import Foundation
import Testing
@testable import AtlasCore

struct PluginCacheTests {
    private let base = ".codex/plugins/cache/test-market/example"

    private func version(_ version: String, in home: TestHome) throws -> URL {
        try home.writeJSON(["name": "example", "version": version], to: "\(base)/\(version)/.codex-plugin/plugin.json")
        _ = try home.makeSkill(at: "\(base)/\(version)/skills/example")
        return home.home.appending(path: "\(base)/\(version)")
    }

    @Test func movesOnlyReviewedOlderVersion() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let old = try version("1.9.0", in: home)
        let current = try version("1.10.0", in: home)
        let entries = try await home.library.pluginCacheVersions()
        #expect(entries.filter(\.canRemove).map(\.version) == ["1.9.0"], "\(entries.map { ($0.version, $0.reason) })")
        let candidate = try #require(entries.filter(\.canRemove).first)
        let bin = home.home.appending(path: "test-trash")
        try await home.library.trashPluginCacheVersion(candidate) { try FileManager.default.moveItem(at: $0, to: bin) }
        #expect(!exists(old))
        #expect(exists(bin.appending(path: "skills/example/SKILL.md")))
        #expect(exists(current))
    }

    @Test func rejectsChangedContentsAndNewlyCurrentVersion() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let old = try version("1.0.0", in: home)
        let current = try version("2.0.0", in: home)
        let first = try #require(try await home.library.pluginCacheVersions().filter(\.canRemove).first)
        try home.write("local edits", to: old.appending(path: "skills/example/SKILL.md"))
        await #expect(throws: AtlasError.self) {
            try await home.library.trashPluginCacheVersion(first) { _ in Issue.record("Moved a changed version") }
        }
        let fresh = try #require(try await home.library.pluginCacheVersions().filter(\.canRemove).first)
        try FileManager.default.removeItem(at: current)
        await #expect(throws: AtlasError.self) {
            try await home.library.trashPluginCacheVersion(fresh) { _ in Issue.record("Moved current version") }
        }
    }

    @Test func protectsLinksAndAmbiguousVersions() async throws {
        let home = try TestHome()
        defer { home.cleanUp() }
        let old = try version("1.0.0", in: home)
        _ = try version("2.0.0", in: home)
        let link = home.home.appending(path: ".agents/skills/example")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: old.appending(path: "skills/example"))
        #expect(try await home.library.pluginCacheVersions().allSatisfy { !$0.canRemove })
        try FileManager.default.removeItem(at: link)
        let alias = old.deletingLastPathComponent().appending(path: "latest")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: old)
        #expect(try await home.library.pluginCacheVersions().allSatisfy { !$0.canRemove })
        try FileManager.default.removeItem(at: alias)
        _ = try version("local", in: home)
        #expect(try await home.library.pluginCacheVersions().allSatisfy { !$0.canRemove })
    }
}
