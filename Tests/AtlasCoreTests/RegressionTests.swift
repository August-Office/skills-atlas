import Foundation
import Testing
@testable import AtlasCore

/// Regressions found by running AtlasCore and the CLI against edge-case fixture homes.
struct ScanRegressionTests {
    @Test func frontmatterDelimitersMayHaveTrailingWhitespace() throws {
        let manifest = try SkillManifest.read(Data("---  \nname: spaced\ndescription: Trailing spaces\n---\t\nBody\n".utf8), fallback: "folder")
        #expect(manifest.name == "spaced")
        #expect(manifest.warning == nil)
        let instructions = try SkillInstructions.read(Data("--- \nname: spaced\n--- \nBody".utf8))
        #expect(instructions.body == "Body")
        // A longer rule is not a delimiter.
        #expect(try SkillManifest.read(Data("----\nname: no\n----\n".utf8), fallback: "folder").name == "folder")
    }

    @Test func unreadableSkillFolderIsReportedNotSilentlyDropped() async throws {
        let fixture = try TestHome()
        let locked = try fixture.makeSkill(at: ".claude/skills/locked")
        try fixture.makeSkill(at: ".claude/skills/open", name: "open")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            fixture.cleanUp()
        }
        let catalog = await fixture.library.scan()
        #expect(catalog.skills.map(\.id) == ["open"])
        #expect(catalog.issues.contains { $0.kind == .unreadableFolder && $0.path == locked.path })
    }
}
