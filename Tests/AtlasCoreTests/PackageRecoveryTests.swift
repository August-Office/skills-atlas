import Darwin
import Foundation
import Testing
@testable import AtlasCore

struct PackageRecoveryTests {
    enum Boundary: CaseIterable, Sendable { case staged, journaled, renamed, finalized }

    /// Build the exact durable states left by a process exit, without running cleanup defers.
    @Test(arguments: Boundary.allCases, [true, false])
    func restart(at boundary: Boundary, replacing: Bool) async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let target = fixture.home.appending(path: ".claude/skills/example", directoryHint: .isDirectory)
        let staging = try fixture.makeSkill(at: ".claude/skills/.atlas-update-\(UUID())", body: "New")
        let key = target.appending(path: "SKILL.md").path
        let link = fixture.home.appending(path: ".cursor/skills/example")
        let linkedKey = link.appending(path: "SKILL.md").path
        let now = Date()
        var history = Library.History()
        var previous: String?
        if replacing {
            try fixture.makeSkill(at: ".claude/skills/example", body: "Old")
            previous = try await fixture.library.inventory(folder: target).fingerprint
            history.locations[key] = .init(identity: FileIdentity(target), firstSeen: now,
                installation: .init(date: now, source: "old", fingerprint: previous))
            try fixture.folder(".cursor/skills")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            history.locations[linkedKey] = history.locations[key]
        }
        let digest = try #require(try await fixture.library.inventory(folder: staging).fingerprint)
        let next = Library.Seen(identity: FileIdentity(staging), firstSeen: now,
                                installation: .init(date: now, source: "new", fingerprint: digest))
        if boundary != .staged {
            history.pendingPackage = .init(target: target, staging: staging, previousIdentity: FileIdentity(target),
                                           previousDigest: previous, next: next)
        }
        try await fixture.library.saveHistory(history)
        history = try await fixture.library.readHistory()
        let renamed = boundary == .renamed || boundary == .finalized
        if renamed {
            try #require(renamex_np(staging.path, target.path, UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)) == 0)
        }
        if boundary == .finalized {
            history.pendingPackage = nil
            history.locations[key] = next
            if replacing { history.locations[linkedKey] = next }
            try await fixture.library.saveHistory(history)
        }
        for _ in 0..<2 {
            let reopened = fixture.reopened()
            let recovered = try await reopened.loadHistory()
            #expect(recovered.pendingPackage == nil)
            #expect(recovered.locations[key]?.installation?.source == (renamed ? "new" : replacing ? "old" : nil))
            #expect(recovered.locations[key]?.identity == FileIdentity(target))
            if replacing {
                #expect(recovered.locations[linkedKey] == recovered.locations[key])
                #expect(isSymbolicLink(link))
            }
            if renamed || replacing {
                let actual = try await reopened.inventory(folder: target)
                #expect(actual.fingerprint == recovered.locations[key]?.installation?.fingerprint)
            }
        }
        if boundary == .journaled || boundary == .renamed { #expect(!exists(staging)) }
    }

    @Test func malformedStagingNameLeavesTheFolderAlone() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let target = fixture.home.appending(path: ".claude/skills/example")
        let staging = try fixture.makeSkill(at: ".claude/skills/.atlas-import-personal")
        let digest = try await fixture.library.inventory(folder: staging).fingerprint
        let next = Library.Seen(identity: FileIdentity(staging), firstSeen: Date(),
                                installation: .init(date: Date(), source: "new", fingerprint: digest))
        var history = Library.History()
        history.pendingPackage = .init(target: target, staging: staging, previousIdentity: nil, previousDigest: nil, next: next)
        try await fixture.library.saveHistory(history)
        await #expect(throws: AtlasError.self) { try await fixture.reopened().loadHistory() }
        #expect(exists(staging))
        #expect(try await fixture.library.readHistory().pendingPackage != nil)
    }

    @Test func changedStagingPreservesBothFoldersAndJournal() async throws {
        let fixture = try ProjectFixture()
        defer { fixture.cleanUp() }
        let target = try fixture.makeSkill(at: ".claude/skills/example")
        let staging = try fixture.makeSkill(at: ".claude/skills/.atlas-update-\(UUID())")
        let hash = try await fixture.library.inventory(folder: target).fingerprint
        let now = Date()
        let next = Library.Seen(identity: FileIdentity(staging), firstSeen: now,
                                installation: .init(date: now, source: "new", fingerprint: hash))
        var history = Library.History()
        history.pendingPackage = .init(target: target, staging: staging, previousIdentity: FileIdentity(target),
                                       previousDigest: hash, next: next)
        let other = fixture.reopened()
        let stale = try await other.loadHistory()
        try await fixture.library.saveHistory(history)
        await #expect(throws: AtlasError.self) { try await other.saveHistory(stale) }
        try fixture.write("edited", to: staging.appending(path: "notes"))
        let reopened = fixture.reopened()
        await #expect(throws: AtlasError.self) { try await reopened.loadHistory() }
        #expect(try await reopened.readHistory().pendingPackage != nil)
        #expect(try fixture.read(staging.appending(path: "notes")) == "edited")
        #expect(exists(target))
    }
}
