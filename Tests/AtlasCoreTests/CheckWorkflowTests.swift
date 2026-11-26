import Foundation
import Testing
import Yams
@testable import AtlasCore

struct CheckWorkflowTests {
    private let sha = "0123456789abcdef0123456789abcdef01234567"

    /// The `uses:` value of the Atlas step, read the way GitHub reads the YAML.
    private func actionReference(_ workflow: CheckWorkflow) throws -> String? {
        let document = try #require(try Yams.load(yaml: workflow.text) as? [String: Any])
        let steps = try #require(((document["jobs"] as? [String: Any])?["check"] as? [String: Any])?["steps"] as? [[String: Any]])
        let step = steps.first { ($0["uses"] as? String)?.hasPrefix(CheckWorkflow.actionRepository + "@") == true }
        #expect((step?["with"] as? [String: Any])?["fail-on"] as? String == workflow.failOn)
        return step?["uses"] as? String
    }

    @Test func pinsTheReleaseCommitWhenKnown() throws {
        let workflow = CheckWorkflow(version: "0.2.0", failOn: "warning", commit: sha)
        #expect(workflow.commit == sha)
        #expect(workflow.text.contains("      - uses: August-Office/skills-atlas@\(sha) # v0.2.0\n"))
        #expect(!workflow.text.contains("A tag can be moved"))
        #expect(try actionReference(workflow) == "August-Office/skills-atlas@\(sha)")
    }

    @Test func fallsBackToTheTagWithAWarning() throws {
        let workflow = CheckWorkflow(version: "0.2.0")
        #expect(workflow.commit == nil)
        #expect(workflow.text.contains("""
                  # A tag can be moved. Replace v0.2.0 with the release's full commit SHA to pin it.
                  - uses: August-Office/skills-atlas@v0.2.0
                    with:
                      fail-on: critical
            """))
        #expect(try actionReference(workflow) == "August-Office/skills-atlas@v0.2.0")
    }

    @Test func ignoresAnythingButAFullLowercaseSHA() throws {
        for bad in ["", "abc123", String(sha.dropLast()), sha + "0", sha.uppercased(),
                    "0123456789abcdef0123456789abcdef0123456g", "v0.2.0", "\(sha.dropLast())\n"] {
            #expect(CheckWorkflow.validCommit(bad) == nil)
            let workflow = CheckWorkflow(version: "0.2.0", commit: bad)
            #expect(workflow.commit == nil)
            #expect(try actionReference(workflow) == "August-Office/skills-atlas@v0.2.0")
        }
        #expect(CheckWorkflow.validCommit(sha) == sha)
    }

    @Test func textIsTheSameApartFromTheActionLine() {
        let pinned = CheckWorkflow(version: "0.2.0", commit: sha).text.split(separator: "\n")
        let tagged = CheckWorkflow(version: "0.2.0").text.split(separator: "\n")
        #expect(pinned.filter { !$0.contains("skills-atlas@") } == tagged.filter { !$0.contains("skills-atlas@") && !$0.contains("A tag can be moved") })
    }
}
