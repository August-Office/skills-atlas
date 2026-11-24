import Foundation
import Testing
@testable import AtlasCore

struct HealthManifestTests {
    private func validate(_ text: String, folder: String? = "my-skill", paths: Set<String> = []) -> [Finding] {
        ManifestValidator.validate(Data(text.utf8), folderName: folder, paths: paths).findings
    }

    @Test func validManifestHasNoFindings() {
        let findings = validate("""
            ---
            name: my-skill
            description: Formats tables when the user asks.
            license: MIT
            compatibility: Requires Python 3.11
            metadata:
              author: someone
              version: "1.0"
            allowed-tools: Read Grep
            ---
            # Steps

            See [the guide](references/guide.md) and run `scripts/run.py`.
            """, paths: ["references", "references/guide.md", "scripts", "scripts/run.py"])
        #expect(findings.isEmpty, "\(findings.map(\.id))")
    }

    @Test func missingFileAndFrontmatterProblems() {
        #expect(ManifestValidator.validate(nil, folderName: "x", paths: []).findings.has(.manifestMissingManifest))
        #expect(validate("# Just a body\n").has(.manifestMissingFrontmatter))
        #expect(validate("---\nname: my-skill\ndescription: x\n# no closing\n").has(.manifestUnterminatedFrontmatter))
        let empty = validate("---\n---\nBody\n")
        #expect(empty.has(.manifestMissingName) && empty.has(.manifestMissingDescription))
    }

    @Test func yamlErrorReportsFileLine() throws {
        // Line 3 of the file holds the broken mapping.
        let findings = validate("---\nname: my-skill\ndescription: [unclosed\nlicense: MIT\n---\nBody\n")
        let error = try #require(findings.with(.manifestYAMLError).first)
        #expect(error.line != nil)
        #expect((error.line ?? 0) >= 3)
        #expect(error.file == "SKILL.md")
    }

    @Test(arguments: [
        ("PDF-Processing", "uppercase"),
        ("-pdf", "starts or ends"),
        ("pdf--processing", "consecutive"),
        ("pdf_processing", "other than"),
    ])
    func invalidNames(name: String, reason: String) throws {
        let findings = validate("---\nname: \(name)\ndescription: x\n---\nBody\n", folder: name)
        let finding = try #require(findings.with(.manifestInvalidName).first)
        #expect(finding.explanation.contains(reason))
        #expect(finding.line == 2)
    }

    @Test func nameLengthAndFolderMatch() {
        let long = String(repeating: "a", count: 65)
        #expect(validate("---\nname: \(long)\ndescription: x\n---\nBody\n", folder: long).has(.manifestNameTooLong))
        #expect(validate("---\nname: other\ndescription: x\n---\nBody\n").has(.manifestNameMismatch))
        // A staged download's folder name isn't meaningful.
        #expect(!validate("---\nname: other\ndescription: x\n---\nBody\n", folder: nil).has(.manifestNameMismatch))
    }

    @Test func fieldLengthsAndTypes() {
        let description = String(repeating: "d", count: 1025)
        #expect(validate("---\nname: my-skill\ndescription: \(description)\n---\nBody\n").has(.manifestDescriptionTooLong))
        let compatibility = String(repeating: "c", count: 501)
        #expect(validate("---\nname: my-skill\ndescription: x\ncompatibility: \(compatibility)\n---\nBody\n").has(.manifestCompatibilityLength))
        #expect(validate("---\nname: 42\ndescription: x\n---\nBody\n").has(.manifestInvalidFieldType, .warning))
        #expect(validate("---\nname: my-skill\ndescription: x\nmetadata: just text\n---\nBody\n").has(.manifestInvalidFieldType, .warning))
        #expect(validate("---\nname: my-skill\ndescription: x\nallowed-tools: {a: b}\n---\nBody\n").has(.manifestInvalidFieldType, .warning))
        #expect(validate("---\nname: my-skill\ndescription: x\nmetadata:\n  tags: [a, b]\n---\nBody\n").has(.manifestInvalidFieldType, .info))
        // Quoted numbers are text; YAML lists of tools are accepted.
        #expect(validate("---\nname: my-skill\ndescription: \"123\"\nallowed-tools:\n  - Read\n  - Grep\n---\nBody\n").isEmpty)
    }

    @Test func unknownFieldsAreInfoButAgentFieldsAreKnown() {
        let findings = validate("---\nname: my-skill\ndescription: x\nfrobnicate: yes\nmodel: some-model\nuser-invocable: true\n---\nBody\n")
        #expect(findings.with(.manifestUnknownField).map(\.severity) == [.info])
        #expect(findings.with(.manifestUnknownField).first?.line == 4)
    }

    @Test func encodingAndBody() {
        var bom = Data([0xEF, 0xBB, 0xBF])
        bom.append(Data("---\nname: my-skill\ndescription: x\n---\nBody\n".utf8))
        let bomFindings = ManifestValidator.validate(bom, folderName: "my-skill", paths: []).findings
        #expect(bomFindings.map(\.rule) == [.manifestByteOrderMark])

        let latin1 = Data([0x2D, 0x2D, 0x2D, 0x0A, 0xFF, 0xFE, 0x0A])
        #expect(ManifestValidator.validate(latin1, folderName: nil, paths: []).findings.has(.manifestNotUTF8))

        #expect(validate("---\nname: my-skill\ndescription: x\n---\n\n   \n").has(.manifestEmptyBody))
        let long = (0..<520).map { "Line \($0)" }.joined(separator: "\n")
        #expect(validate("---\nname: my-skill\ndescription: x\n---\n\(long)\n").has(.manifestLongBody, .info))
    }

    @Test func crlfManifestsParse() {
        #expect(validate("---\r\nname: my-skill\r\ndescription: x\r\n---\r\nBody\r\n").isEmpty)
    }

    @Test func missingReferences() throws {
        let findings = validate("""
            ---
            name: my-skill
            description: x
            ---
            Read [guide](references/missing.md), [anchor](#steps), [web](https://example.com/x.md).
            Also [ok](references/ok.md#part) and ![img](assets/logo.png "Logo").
            Run `scripts/gone.sh` or scripts/there.sh.
            Placeholders like `scripts/<name>.py` and references/*.md are skipped.
            ```
            ├── scripts/example.py
            ```
            See [parent](../shared/notes.md).
            """, paths: ["references/ok.md", "assets/logo.png", "scripts/there.sh"])
        let missing = findings.with(.missingReferencedFile)
        #expect(Set(missing.compactMap(\.evidence)) == ["references/missing.md", "scripts/gone.sh"])
        #expect(missing.first { $0.evidence == "references/missing.md" }?.severity == .warning)
        #expect(missing.first { $0.evidence == "references/missing.md" }?.line == 5)
        #expect(missing.first { $0.evidence == "scripts/gone.sh" }?.severity == .info)
        #expect(findings.has(.referenceOutsidePackage, .info))
    }

    @Test func toolTokenizerKeepsParentheses() {
        #expect(ManifestValidator.tokenizeTools("Bash(git status:*) Read, Grep") == ["Bash(git status:*)", "Read", "Grep"])
    }
}
