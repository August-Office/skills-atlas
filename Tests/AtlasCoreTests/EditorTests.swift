import Foundation
import Testing
@testable import AtlasCore

struct EditorTests {
    @Test(arguments: SkillTemplate.all)
    func everyTemplateProducesAValidManifest(_ template: SkillTemplate) async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let text = template.document(name: "my-skill", description: "Use when: testing templates")
        #expect(fixture.library.validate(text: text, folderName: "my-skill").isEmpty)
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: "")
        #expect(manifest.description == "Use when: testing templates")
    }

    @Test(arguments: ["First line\nSecond line", "Steps:\n---\nAsk for review.", "true"])
    func descriptionsRoundTripThroughFrontmatter(_ description: String) throws {
        let text = SkillTemplate.all[0].document(name: "example", description: description)
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: "")
        #expect(manifest.description == description)
    }

    @Test(arguments: ["123", "true", "null"])
    func yamlLikeNamesRemainText(_ name: String) throws {
        let text = SkillTemplate.all[0].document(name: name, description: "A test skill.")
        let manifest = try SkillManifest.read(Data(text.utf8), fallback: "")
        #expect(manifest.name == name)
        #expect(manifest.warning == nil)
    }

    @Test func createsFromTemplateAndRecordsItInTheLibrary() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let template = try #require(SkillTemplate.all.first { $0.id == "review" })
        let folder = try await fixture.library.create(name: "team-review", description: "Review checklist", template: template,
                                                     agent: .claude, project: nil)
        #expect(folder.path == fixture.home.appending(path: ".claude/skills/team-review").path)
        let location = try #require(await fixture.library.scan().skills.only?.locations.only)
        #expect(location.manifest.name == "team-review")
        #expect(location.installedAt != nil)
        await #expect(throws: AtlasError.self) {
            try await fixture.library.create(name: "team-review", description: "Again", template: template, agent: .claude, project: nil)
        }
    }

    @Test func saveRefusesExternalChangesUnlessConfirmed() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: ".claude/skills/example")
        let file = folder.appending(path: "SKILL.md")
        var editing = try await fixture.library.edit(file)
        editing.text += "\nMore instructions.\n"
        #expect(editing.hasChanges)
        try fixture.write("---\nname: example\ndescription: Changed elsewhere\n---\n", to: file)
        await #expect(throws: AtlasError.self) { try await fixture.library.save(editing) }
        let saved = try await fixture.library.save(editing, overwriteExternalChanges: true)
        #expect(!saved.hasChanges)
        #expect(try String(contentsOf: file, encoding: .utf8).hasSuffix("More instructions.\n"))
    }

    @Test func validationExplainsCommonMistakes() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let library = fixture.library
        #expect(library.validate(text: "# No frontmatter", folderName: "x").first?.line == 1)
        #expect(library.validate(text: "---\nname: Bad Name\ndescription: d\n---\n", folderName: "").count == 1)
        #expect(library.validate(text: "---\nname: other\ndescription: d\n---\n", folderName: "example").first?.message.contains("folder") == true)
        #expect(library.validate(text: "---\nname: example\n---\n", folderName: "example").contains { $0.message.contains("description") })
    }

    @Test func duplicatesWholePackageUnderANewName() async throws {
        let fixture = try TestHome()
        defer { fixture.cleanUp() }
        let folder = try fixture.makeSkill(at: ".claude/skills/example")
        try fixture.write("helper", to: folder.appending(path: "scripts/helper.sh"))
        let location = try #require(await fixture.library.scan().skills.only?.locations.only)
        let copy = try await fixture.library.duplicate(location, as: "example-copy", agent: .claude, project: nil)
        #expect(FileManager.default.fileExists(atPath: copy.appending(path: "scripts/helper.sh").path))
        let manifest = try SkillManifest.read(Data(contentsOf: copy.appending(path: "SKILL.md")), fallback: "")
        #expect(manifest.name == "example-copy")
        #expect(Set(await fixture.library.scan().skills.map(\.id)) == ["example", "example-copy"])
    }
}

extension SkillTemplate: CustomTestStringConvertible {
    public var testDescription: String { id }
}
