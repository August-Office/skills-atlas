import Foundation
import Security
import Testing
@testable import AtlasCore

/// Regressions found when the change log, linked installs and Health fixes were merged together.
struct IntegrationFixTests {
    private static func makeLibrary(_ fixture: HealthFixture) -> Library {
        Library(home: fixture.root, stateDirectory: fixture.root.appending(path: "atlas-state"), environment: [:])
    }

    @Test func recentChangesCanUndoAHealthFix() async throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let library = Self.makeLibrary(fixture)
        let folder = fixture.root.appending(path: ".claude/skills/renamed")
        let original = "---\nname: other\ndescription: A skill whose name needs fixing.\n---\nBody.\n"
        try fixture.write(original, to: folder.appending(path: "SKILL.md"))
        let catalog = await library.scan()
        let report = try await HealthAnalyzer(cache: HealthCache()).report(for: catalog, context: HealthContext())
        let fixes = library.healthFixes(for: report.items, catalog: catalog)
        let outcome = await library.applyHealthFixes(fixes)
        let applied = try #require(outcome.applied.first)
        let entry = ChangeRecord(kind: .healthFix, skillID: "renamed", skillName: "renamed", payload: .healthFix(HealthFixRecord(applied: applied)))
        try await library.recordChange(entry)
        // The record describes the fixed folder, so an untouched fix can be undone later.
        try await library.undoChange(entry)
        #expect(try String(contentsOf: folder.appending(path: "SKILL.md"), encoding: .utf8) == original)
    }

    @Test func undoingALinkedInstallRemovesItsLinksToo() async throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let library = Self.makeLibrary(fixture)
        let real = fixture.root.appending(path: ".agents/skills/shared")
        try fixture.write("---\nname: shared\ndescription: Installed once for several agents.\n---\nBody.\n", to: real.appending(path: "SKILL.md"))
        let link = fixture.root.appending(path: ".claude/skills/shared")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let fingerprint = try #require(try PackageScanner.inventory(of: real).fingerprint)
        let entry = ChangeRecord(kind: .install, skillID: "shared", skillName: "shared",
                                 payload: .install(InstallRecord(folder: real, skillName: "shared", fingerprint: fingerprint, otherFolders: [link])))
        try await library.recordChange(entry)
        try await library.undoChange(entry)
        var info = stat()
        #expect(lstat(link.path, &info) != 0)
        #expect(!FileManager.default.fileExists(atPath: real.path))
    }

    @Test func undoingAnInstallRefusesWhenALinkNowPointsElsewhere() async throws {
        let fixture = try HealthFixture()
        defer { fixture.cleanUp() }
        let library = Self.makeLibrary(fixture)
        let real = fixture.root.appending(path: ".agents/skills/moved")
        try fixture.write("---\nname: moved\ndescription: Installed once for several agents.\n---\nBody.\n", to: real.appending(path: "SKILL.md"))
        let elsewhere = fixture.root.appending(path: "elsewhere/moved")
        try fixture.write("---\nname: moved\ndescription: Someone else's copy.\n---\nBody.\n", to: elsewhere.appending(path: "SKILL.md"))
        let link = fixture.root.appending(path: ".claude/skills/moved")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        let fingerprint = try #require(try PackageScanner.inventory(of: real).fingerprint)
        let entry = ChangeRecord(kind: .install, skillID: "moved", skillName: "moved",
                                 payload: .install(InstallRecord(folder: real, skillName: "moved", fingerprint: fingerprint, otherFolders: [link])))
        try await library.recordChange(entry)
        await #expect(throws: (any Error).self) { try await library.undoChange(entry) }
        #expect(FileManager.default.fileExists(atPath: real.path))
    }

    @Test func onlyBrokenSignaturesCountAsTampering() {
        func severity(_ status: OSStatus) -> FindingSeverity { BinarySignature.classify(status).severity }
        #expect(severity(errSecCSSignatureFailed) == .critical)
        #expect(severity(errSecCSUnsigned) == .warning)
        // Object files and debug symbols aren't code Security can check, which isn't tampering.
        #expect(severity(errSecCSBadObjectFormat) == .warning)
        #expect(severity(errSecCSStaticCodeNotFound) == .warning)
    }
}
