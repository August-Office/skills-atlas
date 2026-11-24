import Foundation
import Testing
@testable import AtlasCLI

struct ParserTests {
    private func parse(_ words: String...) -> Result<Invocation, UsageError> { ArgumentParser.parse(words) }

    @Test func parsesEachCommand() {
        #expect(parse("list") == .success(.list(project: nil, json: false)))
        #expect(parse("list", "--json", "--project", "/p") == .success(.list(project: "/p", json: true)))
        #expect(parse("list", "--project=/p") == .success(.list(project: "/p", json: false)))
        #expect(parse("health", "--fail-on", "Warning") == .success(.health(project: nil, json: false, failOn: .warning)))
        #expect(parse("lock", "verify", "--project", "/p", "--json") == .success(.lockVerify(project: "/p", json: true)))
        #expect(parse("lock", "write", "--project", "/p") == .success(.lockWrite(project: "/p")))
        #expect(parse("export", "inventory", "--output", "/o.md", "--format", "markdown")
                == .success(.exportInventory(output: "/o.md", format: .markdown)))
        #expect(parse("export", "inventory", "--output", "/o.json") == .success(.exportInventory(output: "/o.json", format: .json)))
        #expect(parse("--version") == .success(.version))
    }

    @Test func helpAtAnyLevel() {
        #expect(parse("--help") == .success(.help(.general)))
        #expect(parse("health", "--help") == .success(.help(.health)))
        #expect(parse("lock", "verify", "-h") == .success(.help(.lockVerify)))
        #expect(parse("export", "--help") == .success(.help(.export)))
        #expect(parse("help", "lock", "write") == .success(.help(.lockWrite)))
    }

    @Test func rejectsMistakes() {
        func failure(_ words: [String]) -> UsageError? {
            if case .failure(let error) = ArgumentParser.parse(words) { return error }
            return nil
        }
        #expect(failure([])?.message == "Missing command.")
        #expect(failure(["frobnicate"])?.message.contains("Unknown command") == true)
        #expect(failure(["--nope"])?.message.contains("Unknown option") == true)
        #expect(failure(["list", "--nope"])?.topic == .list)
        #expect(failure(["list", "extra"])?.message.contains("Unexpected argument") == true)
        #expect(failure(["list", "--project"])?.message == "--project needs a value.")
        #expect(failure(["list", "--project", "--json"])?.message == "--project needs a value.")
        #expect(failure(["list", "--json=1"])?.message.contains("doesn’t take a value") == true)
        #expect(failure(["list", "--project", "a", "--project", "b"])?.message.contains("more than once") == true)
        #expect(failure(["health", "--fail-on", "bad"])?.message.contains("Invalid severity") == true)
        #expect(failure(["lock"])?.topic == .lock)
        #expect(failure(["lock", "verify"])?.message == "lock verify needs --project <path>.")
        #expect(failure(["lock", "wipe"])?.message.contains("Unknown subcommand") == true)
        #expect(failure(["export", "inventory"])?.topic == .exportInventory)
        #expect(failure(["export", "inventory", "--output", "x", "--format", "csv"])?.message.contains("Invalid format") == true)
    }

    @Test func versionMatchesVersionFile() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "VERSION")
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(Usage.version == text)
    }
}
