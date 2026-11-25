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

struct YAMLRegressionTests {
    /// Yams force-unwraps mapping keys as strings, so these used to crash the app during a scan.
    static let nonTextKeys = [
        "---\n[a]: b\nname: keyed\ndescription: Has a list key\n---\nBody\n",
        "---\nname: keyed\ndescription: Has a map key\nmetadata:\n  {a: b}: c\n  version: \"2\"\n---\nBody\n",
        "---\nname: keyed\ndescription: Has a set\nx: !!set {[a]: null}\n---\nBody\n",
    ]

    @Test(arguments: nonTextKeys) func nonTextMappingKeysAreSkipped(_ text: String) throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: "folder")
        #expect(manifest.name == "keyed")
        _ = ManifestValidator.validate(Data(text.utf8), folderName: "keyed", paths: [])
        _ = fixture.library.validate(text: text, folderName: "keyed")
        #expect(SkillTemplate.yamlScalar("{[a]: b}") != "")
    }

    @Test func aliasExpansionIsBounded() throws {
        var lines = ["a0: &a0 [x, x, x, x, x, x, x, x, x, x]"]
        for level in 1...8 {
            lines.append("a\(level): &a\(level) [" + Array(repeating: "*a\(level - 1)", count: 10).joined(separator: ", ") + "]")
        }
        let yaml = lines.joined(separator: "\n")
        let text = "---\nname: laughs\ndescription: Many aliases\n\(yaml)\nhooks:\n  h: *a8\n---\nBody\n"
        let clock = ContinuousClock()
        let elapsed = try clock.measure {
            let manifest = try SkillManifest.read(Data(text.utf8), fallback: "folder")
            // Over budget: the fields can't be trusted, so the folder name stands in.
            #expect(manifest.name == "folder")
            _ = ManifestValidator.validate(Data(text.utf8), folderName: "laughs", paths: [])
        }
        #expect(elapsed < .seconds(5))
    }

    @Test func deepNestingDoesNotOverflowTheStack() throws {
        let depth = 5_000
        let text = "---\nname: deep\ndescription: Nested\nx: " + String(repeating: "[", count: depth) + String(repeating: "]", count: depth) + "\n---\n"
        _ = try? SkillManifest.read(Data(text.utf8), fallback: "folder")
        _ = ManifestValidator.validate(Data(text.utf8), folderName: "deep", paths: [])
    }
}
