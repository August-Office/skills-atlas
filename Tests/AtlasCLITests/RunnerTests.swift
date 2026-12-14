import Foundation
import Testing
@testable import AtlasCLI
@testable import AtlasCore

private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var out: [String] = []
    private var err: [String] = []
    var streams: Streams {
        Streams(out: { [self] line in lock.withLock { out.append(line) } }, err: { [self] line in lock.withLock { err.append(line) } })
    }
    var stdout: String { lock.withLock { out.joined(separator: "\n") } }
    var stderr: String { lock.withLock { err.joined(separator: "\n") } }
}

/// A fake home with a state folder, so nothing touches the real library.
private struct Home {
    let root: URL
    var environment: Environment {
        Environment(home: root.appending(path: "home"), libraryState: root.appending(path: "state"), variables: [:])
    }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "atlas-cli-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "home"), withIntermediateDirectories: true)
    }

    func skill(_ relative: String, name: String, body: String = "# Body") throws {
        let folder = root.appending(path: relative, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\nname: \(name)\ndescription: A skill called \(name) that does a thing when asked.\n---\n\(body)\n"
            .write(to: folder.appending(path: "SKILL.md"), atomically: true, encoding: .utf8)
    }

    func run(_ arguments: [String]) async -> (code: Int32, out: String, err: String) {
        let collector = Collector()
        let code = await AtlasCommandLine.run(arguments, streams: collector.streams, environment: environment)
        return (code, collector.stdout, collector.stderr)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

struct RunnerTests {
    @Test func readOnlySessionLeavesInterruptedInstallForTheApp() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let env = home.environment
        let library = Library(home: env.home, stateDirectory: env.libraryState, environment: [:])
        let target = env.home.appending(path: ".claude/skills/example")
        let name = ".atlas-import-\(UUID())"
        let staging = target.deletingLastPathComponent().appending(path: name)
        try home.skill("home/.claude/skills/" + name, name: "example")
        let digest = try await library.inventory(folder: staging).fingerprint
        let next = Library.Seen(identity: FileIdentity(staging), firstSeen: Date(),
                                installation: .init(date: Date(), source: "new", fingerprint: digest))
        var history = Library.History()
        history.pendingPackage = .init(target: target, staging: staging, previousIdentity: nil, previousDigest: nil, next: next)
        try await library.saveHistory(history)
        let result = await home.run(["list", "--json"])
        #expect(result.err.contains("Open Skills Atlas"))
        #expect(FileManager.default.fileExists(atPath: staging.path))
        #expect(try await library.readHistory().pendingPackage != nil)
    }

    @Test func usageErrorsExitTwoWithUsageOnStderr() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let result = await home.run(["bogus"])
        #expect(result.code == ExitCode.usage)
        #expect(result.out.isEmpty)
        #expect(result.err.contains("Unknown command") && result.err.contains("Usage: atlas"))
        let flag = await home.run(["list", "--nope"])
        #expect(flag.code == 2 && flag.err.contains("Usage: atlas list"))
        // A group without its subcommand must fail, not print help and pass.
        let group = await home.run(["lock"])
        #expect(group.code == ExitCode.usage && group.out.isEmpty && group.err.contains("verify"))
        let nothing = await home.run([])
        #expect(nothing.code == ExitCode.usage && nothing.out.isEmpty)
        // `--version` is only `atlas --version`; after a subcommand it must not print and pass.
        let version = await home.run(["list", "--json", "--version"])
        #expect(version.code == ExitCode.usage && version.out.isEmpty && version.err.contains("Unknown option '--version'"))
        let help = await home.run(["help", "list", "extra"])
        #expect(help.code == ExitCode.usage && help.out.isEmpty && help.err.contains("No help for “list extra”."))
    }

    @Test func completionScriptGoesToStdout() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let result = await home.run(["--generate-completion-script", "zsh"])
        #expect(result.code == 0 && result.out.hasPrefix("#compdef atlas") && result.err.isEmpty)
    }

    @Test func helpAndVersionGoToStdout() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let help = await home.run(["health", "--help"])
        #expect(help.code == 0 && help.out.contains("--fail-on") && help.err.isEmpty)
        let version = await home.run(["--version"])
        #expect(version.code == 0 && version.out == "atlas \(Usage.version)")
    }

    @Test func listShowsSkillsAndCopies() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        try home.skill("home/.claude/skills/review", name: "review")
        try home.skill("home/.codex/skills/review", name: "review", body: "# Different")
        try home.skill("home/.claude/skills/lint", name: "lint")
        let text = await home.run(["list"])
        #expect(text.code == 0)
        #expect(text.out.contains("lint") && text.out.contains("review"))

        let json = await home.run(["list", "--json"])
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any])
        let skills = try #require(object["skills"] as? [[String: Any]])
        #expect(skills.compactMap { $0["name"] as? String } == ["lint", "review"])
        let review = try #require(skills.first { $0["name"] as? String == "review" })
        #expect(review["copies"] as? Int == 2 && review["copiesDiffer"] as? Bool == true)
    }

    @Test func listNamesWhoInstalledEachSkill() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        try home.skill("home/.cursor/skills-cursor/loop", name: "loop")
        try home.skill("home/.cursor/skills/mine", name: "mine")
        let text = await home.run(["list"])
        #expect(text.out.contains("INSTALLED BY"))
        let json = await home.run(["list", "--json"])
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any])
        let skills = try #require(object["skills"] as? [[String: Any]])
        #expect(skills.first { $0["name"] as? String == "loop" }?["installedBy"] as? [String] == ["Grok Build"])
        #expect(skills.first { $0["name"] as? String == "mine" }?["installedBy"] as? [String] == [])
    }

    @Test func listWarningsNameTheFolder() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let folder = home.root.appending(path: "home/.claude/skills/dangling")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: folder.appending(path: "SKILL.md").path, withDestinationPath: "/nonexistent/SKILL.md")
        let result = await home.run(["list"])
        #expect(result.code == 0)
        #expect(result.err.contains("dangling/SKILL.md: SKILL.md is a link"))
    }

    @Test func healthJSONIsValidAndFailOnControlsExit() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        try home.skill("home/.claude/skills/review", name: "review")
        try home.skill("home/.codex/skills/review", name: "review", body: "# Different")
        let json = await home.run(["health", "--json"])
        #expect(json.code == 0)
        let object = try #require(JSONSerialization.jsonObject(with: Data(json.out.utf8)) as? [String: Any])
        let items = try #require(object["items"] as? [[String: Any]])
        let worst = items.compactMap { $0["severity"] as? String }
        #expect(worst.contains("warning") || worst.contains("critical") || worst.contains("info"))

        let strict = await home.run(["health", "--fail-on", "info"])
        #expect(strict.code == (items.isEmpty ? 0 : ExitCode.checkFailed))
        let lenient = await home.run(["health", "--fail-on", "critical"])
        #expect(lenient.code == (worst.contains("critical") ? ExitCode.checkFailed : 0))
    }

    @Test func lockLifecycle() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let project = home.root.appending(path: "proj")
        try home.skill("proj/.claude/skills/review", name: "review")

        let missing = await home.run(["lock", "verify", "--project", project.path])
        #expect(missing.code == ExitCode.checkFailed && missing.out.contains("No skills-atlas.lock.json"))

        let write = await home.run(["lock", "write", "--project", project.path])
        #expect(write.code == 0 && write.out.contains("1 skill"))
        #expect(FileManager.default.fileExists(atPath: project.appending(path: "skills-atlas.lock.json").path))

        let clean = await home.run(["lock", "verify", "--project", project.path, "--json"])
        #expect(clean.code == 0)
        let cleanObject = try #require(JSONSerialization.jsonObject(with: Data(clean.out.utf8)) as? [String: Any])
        #expect(cleanObject["drift"] as? Bool == false && cleanObject["lockfilePresent"] as? Bool == true)

        try home.skill("proj/.claude/skills/review", name: "review", body: "# Edited")
        let drift = await home.run(["lock", "verify", "--project", project.path])
        #expect(drift.code == ExitCode.checkFailed && drift.out.contains("modified: review"))
    }

    @Test func runtimeErrorsExitThree() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        let result = await home.run(["lock", "verify", "--project", home.root.appending(path: "nope").path])
        #expect(result.code == ExitCode.runtime && result.err.contains("isn’t a folder"))
    }

    @Test func exportWritesOnlyTheNamedFileAndNeverReplaces() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        try home.skill("home/.claude/skills/review", name: "review")
        let out = home.root.appending(path: "inventory.json")
        let first = await home.run(["export", "inventory", "--output", out.path])
        #expect(first.code == 0)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: out)) as? [String: Any])
        #expect(object["format"] as? String == "skills-atlas.inventory")

        let again = await home.run(["export", "inventory", "--output", out.path])
        #expect(again.code == ExitCode.runtime && again.err.contains("already exists"))

        let markdown = home.root.appending(path: "inventory.md")
        let md = await home.run(["export", "inventory", "--output", markdown.path, "--format", "markdown"])
        #expect(md.code == 0)
        #expect(try String(contentsOf: markdown, encoding: .utf8).hasPrefix("# Skills Atlas inventory"))

        let noParent = await home.run(["export", "inventory", "--output", home.root.appending(path: "x/y.json").path])
        #expect(noParent.code == ExitCode.runtime)
    }

    @Test func scanningLeavesTheRealStateFolderUntouched() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        try home.skill("home/.claude/skills/review", name: "review")
        _ = await home.run(["list"])
        #expect(!FileManager.default.fileExists(atPath: home.environment.libraryState.path))
    }

    @Test func listReadsSavedCustomFoldersWithoutChangingAppState() async throws {
        let home = try Home()
        defer { home.cleanUp() }
        try home.skill("home/team/skills/team-review", name: "team-review")
        try home.skill("home/bot/skills/bot-review", name: "bot-review")
        let state = home.environment.libraryState
        let settings = Data("""
            {"customDirectories":[{"path":"~/team/skills","agents":["cursor"],"depth":1}],
             "customAgents":[{"id":"custom-team-bot","name":"Team Bot","globalDirectories":["~/bot/skills"],"projectDirectories":[]}]}
            """.utf8)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let file = state.appending(path: "agents.json")
        try settings.write(to: file)

        let result = await home.run(["list", "--json"])
        #expect(result.code == ExitCode.success)
        #expect(result.out.contains("team-review"))
        #expect(result.out.contains("cursor"))
        #expect(result.err.isEmpty)

        let inventory = home.root.appending(path: "inventory.json")
        let exported = await home.run(["export", "inventory", "--output", inventory.path])
        #expect(exported.code == ExitCode.success)
        let content = try String(contentsOf: inventory, encoding: .utf8)
        #expect(content.contains("bot-review"))
        #expect(content.contains("Team Bot"))
        #expect(try Data(contentsOf: file) == settings)
        #expect(try FileManager.default.contentsOfDirectory(atPath: state.path) == ["agents.json"])
        let otherHome = try Home()
        defer { otherHome.cleanUp() }
        try otherHome.skill("home/team/skills/team-review", name: "team-review")
        let otherResult = await otherHome.run(["list", "--json"])
        #expect(!otherResult.out.contains("team-review"))
    }
}
