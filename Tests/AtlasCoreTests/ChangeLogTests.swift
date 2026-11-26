import Foundation
import Testing
@testable import AtlasCore

struct ChangeLogTests {
    @Test func recordsAndUndoesRemovalAcrossRelaunch() async throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: ".agents/skills/removable", name: "removable")
        let catalog = await fixture.library.scan()
        let skill = try #require(catalog.skills.first { $0.id == "removable" })
        let location = try #require(skill.locations.first)

        let (_, record) = try await fixture.library.recordedMoveToTrash(location)
        try await fixture.library.recordChange(ChangeRecord(
            kind: .removal, skillID: skill.id, skillName: skill.displayName, payload: .removal(record)
        ))
        #expect(!(try await fixture.library.scan()).skills.contains { $0.id == "removable" })

        let relaunch = Library(home: fixture.home, stateDirectory: fixture.state, environment: [:])
        let log = try await relaunch.loadChangeLog()
        let entry = try #require(log.entries.first)
        try await relaunch.undoChange(entry)

        let restored = await relaunch.scan()
        #expect(restored.skills.contains { $0.id == "removable" })
        let relog = try await relaunch.loadChangeLog()
        #expect(relog.entries.first?.isUndone == true)
    }

    @Test func refusesRemovalUndoWhenPathChanged() async throws {
        let fixture = try LibraryTests.Fixture()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: ".agents/skills/stubborn", name: "stubborn")
        let catalog = await fixture.library.scan()
        let skill = try #require(catalog.skills.first)
        let location = try #require(skill.locations.first)
        let (_, record) = try await fixture.library.recordedMoveToTrash(location)
        let entry = ChangeRecord(kind: .removal, skillID: skill.id, skillName: skill.displayName, payload: .removal(record))
        try await fixture.library.recordChange(entry)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try fixture.write("---\nname: other\ndescription: x\n---\n", to: folder.appending(path: "SKILL.md"))

        await #expect(throws: AtlasError.self) {
            try await fixture.library.undoChange(entry)
        }
    }
}