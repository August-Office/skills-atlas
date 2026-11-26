import Foundation
import Testing
@testable import AtlasCLI

struct ParserTests {
    private func parse(_ words: String...) -> ParseResult { InvocationParser.parse(words) }

    /// The usage error's text, or nil when the words parsed.
    private func failure(_ words: [String]) -> String? {
        if case .usageError(let text) = InvocationParser.parse(words) { return text }
        return nil
    }

    /// The text printed for help, or nil when the words didn't ask for it.
    private func output(_ words: String...) -> String? {
        if case .output(let text) = InvocationParser.parse(words) { return text }
        return nil
    }

    @Test func parsesEachCommand() {
        #expect(parse("list") == .invocation(.list(project: nil, json: false)))
        #expect(parse("list", "--json", "--project", "/p") == .invocation(.list(project: "/p", json: true)))
        #expect(parse("list", "--project=/p") == .invocation(.list(project: "/p", json: false)))
        #expect(parse("health", "--fail-on", "Warning") == .invocation(.health(project: nil, json: false, failOn: .warning)))
        #expect(parse("lock", "verify", "--project", "/p", "--json") == .invocation(.lockVerify(project: "/p", json: true)))
        #expect(parse("lock", "write", "--project", "/p") == .invocation(.lockWrite(project: "/p")))
        #expect(parse("export", "inventory", "--output", "/o.md", "--format", "markdown")
                == .invocation(.exportInventory(output: "/o.md", format: .markdown)))
        #expect(parse("export", "inventory", "--output", "/o.json") == .invocation(.exportInventory(output: "/o.json", format: .json)))
        #expect(parse("--version") == .output("atlas \(Usage.version)"))
        #expect(parse("mcp") == .invocation(.mcp(project: nil, fileContents: true)))
        #expect(parse("mcp", "--no-file-contents", "--project", "/p") == .invocation(.mcp(project: "/p", fileContents: false)))
    }

    @Test func helpAtAnyLevel() {
        #expect(output("--help")?.contains("USAGE: atlas [--version] <subcommand>") == true)
        #expect(output("health", "--help")?.contains("USAGE: atlas health [--project <path>] [--json] [--fail-on <severity>]") == true)
        #expect(output("lock", "verify", "-h")?.contains("USAGE: atlas lock verify --project <path> [--json]") == true)
        #expect(output("export", "--help")?.contains("USAGE: atlas export <subcommand>") == true)
        #expect(output("export", "inventory", "--help")?.contains("--format <format>       Output format. (values: json, markdown; default: json)") == true)
        #expect(output("help", "lock", "write")?.contains("USAGE: atlas lock write --project <path>") == true)
    }

    @Test func generatesCompletionScripts() {
        #expect(output("--generate-completion-script", "zsh")?.hasPrefix("#compdef atlas") == true)
        #expect(output("--generate-completion-script", "bash")?.contains("atlas") == true)
        #expect(output("--generate-completion-script", "fish")?.contains("fail-on") == true)
    }

    /// ArgumentParser words most of these messages; the checks hold on to what each one must say.
    @Test func rejectsMistakes() {
        #expect(failure([])?.hasPrefix("Error: Missing command.") == true)
        #expect(failure(["frobnicate"])?.contains("Unknown command “frobnicate”") == true)
        #expect(failure(["--nope"])?.contains("Unknown option '--nope'") == true)
        #expect(failure(["list", "--nope"])?.contains("Usage: atlas list") == true)
        #expect(failure(["list", "extra"])?.contains("Unexpected argument 'extra'") == true)
        #expect(failure(["list", "--project"])?.contains("Missing value for '--project <path>'") == true)
        #expect(failure(["list", "--project", "--json"])?.contains("Missing value for '--project <path>'") == true)
        #expect(failure(["list", "--project="])?.hasPrefix("Error: Missing value for '--project <path>'") == true)
        #expect(failure(["list", "--project", ""])?.contains("--project needs a value.") == true)
        #expect(failure(["list", "--json=1"])?.contains("does not take any value") == true)
        #expect(failure(["list", "--project", "a", "--project", "b"])?.contains("--project was given more than once.") == true)
        #expect(failure(["export", "inventory", "--output", "a", "--output=b"])?.contains("--output was given more than once.") == true)
        #expect(failure(["health", "--fail-on", "bad"])?.contains("The value 'bad' is invalid for '--fail-on <severity>'") == true)
        #expect(failure(["lock"])?.contains("Missing subcommand for “lock”") == true)
        #expect(failure(["lock"])?.contains("USAGE: atlas lock <subcommand>") == true)
        #expect(failure(["export"])?.contains("Missing subcommand for “export”") == true)
        #expect(failure(["lock", "verify"])?.contains("Missing expected argument '--project <path>'") == true)
        #expect(failure(["lock", "wipe"])?.contains("Unknown subcommand “lock wipe”") == true)
        #expect(failure(["help", "bogus"])?.contains("Unknown command “bogus”") == true)
        #expect(failure(["help", "lock", "wipe"])?.contains("Unknown subcommand “lock wipe”") == true)
        #expect(failure(["export", "inventory"])?.contains("Usage: atlas export inventory") == true)
        #expect(failure(["help", "list", "extra"])?.hasPrefix("Error: No help for “list extra”.") == true)
        #expect(failure(["export", "inventory", "--output", "x", "--format", "csv"])?.contains("The value 'csv' is invalid for '--format <format>'") == true)
    }

    /// `--version` belongs to `atlas` alone: after a subcommand it's an unknown option, as it was
    /// before the tool used ArgumentParser, and subcommand help doesn't offer it.
    @Test func versionOnlyAtTopLevel() {
        #expect(failure(["list", "--json", "--version"])?.hasPrefix("Error: Unknown option '--version'\nUsage: atlas list") == true)
        #expect(failure(["--version", "list"])?.hasPrefix("Error: Unknown option '--version'") == true)
        #expect(failure(["lock", "verify", "--project", "/p", "--version"])?.hasPrefix("Error: Unknown option '--version'") == true)
        #expect(failure(["--version", "--version"])?.hasPrefix("Error: --version can’t be combined with other arguments.") == true)
        #expect(output("--help")?.contains("--version") == true)
        #expect(output("list", "--help")?.contains("--version") == false)
        #expect(output("help", "lock", "write")?.contains("--version") == false)
    }

    /// Only `--`-prefixed words are taken as a missing value; a path may start with one dash.
    @Test func pathsMayStartWithADash() {
        #expect(parse("list", "--project", "-x") == .invocation(.list(project: "-x", json: false)))
        #expect(parse("lock", "write", "--project", "-p") == .invocation(.lockWrite(project: "-p")))
        #expect(parse("export", "inventory", "--output", "-o.json") == .invocation(.exportInventory(output: "-o.json", format: .json)))
        #expect(failure(["export", "inventory", "--output", "--format", "json"])?.hasPrefix("Error: Missing value for '--output <path>'") == true)
    }

    @Test func versionMatchesVersionFile() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "VERSION")
        let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(Usage.version == text)
    }
}
