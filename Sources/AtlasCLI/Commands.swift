import ArgumentParser
import Foundation

// The command tree, for swift-argument-parser. These types only parse: each leaf turns its
// options into an `Invocation`, and `AtlasCommandLine` runs it with the streams and environment
// it was given, which keeps the tool testable without touching the real stdout or home folder.

/// A command that does work, as opposed to a group such as `lock` that only holds subcommands.
protocol AtlasCommand: ParsableCommand {
    var invocation: Invocation { get }
    /// Options that take a value and may be given once. ArgumentParser keeps the last of repeated
    /// values; a script that passes two projects almost certainly has a bug, so we refuse instead.
    static var singleValueOptions: [String] { get }
}

/// An empty value (`--project=`) would resolve to the current folder, which is never what a
/// script meant.
///
/// Path options parse `.unconditional`, so a path that starts with a single dash (`-x`) is taken
/// as given. A following option (`--project --json`) is still a missing value, as it was before
/// the tool used ArgumentParser.
private func requireValue(_ value: String?, _ name: String) throws {
    if value?.isEmpty == true { throw ValidationError("\(name) needs a value.") }
    if value?.hasPrefix("--") == true { throw ValidationError("Missing value for '\(name) <path>'") }
}

struct Atlas: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "atlas",
        abstract: "Inspect the Skills Atlas library from scripts and CI.",
        discussion: """
            Reads only; it never installs, removes or changes a skill, and makes no network \
            requests. The exceptions are “atlas lock write”, “atlas export inventory” and \
            “atlas check --sarif”, which write only the file you name.

            Exit codes:
              0  success
              1  a check failed (drift, or findings at or above --fail-on)
              2  usage error
              3  runtime error

            Shell completions: atlas --generate-completion-script zsh|bash|fish
            """,
        subcommands: [List.self, Health.self, Check.self, Lock.self, Export.self, MCPServe.self]
    )

    /// Declared here rather than as the configuration's `version`, which ArgumentParser would
    /// accept, and list in the help, on every subcommand. Valid only as `atlas --version`.
    @Flag(help: "Show the version.")
    var version = false
}

extension Severity: ExpressibleByArgument {
    public init?(argument: String) { self.init(name: argument) }
    public static var allValueStrings: [String] { allCases.map(\.name) }
}

extension CheckFormat: ExpressibleByArgument {
    public init?(argument: String) { self.init(rawValue: argument.lowercased()) }
    public static var allValueStrings: [String] { allCases.map(\.rawValue) }
}

extension OutputFormat: ExpressibleByArgument {
    public init?(argument: String) { self.init(rawValue: argument.lowercased()) }
    public static var allValueStrings: [String] { ["json", "markdown"] }
}

struct List: AtlasCommand {
    static let configuration = CommandConfiguration(
        abstract: "List the skills in the library.",
        discussion: "Shows each skill's name, source, agents, number of copies and whether the copies differ."
    )

    @Option(parsing: .unconditional, help: ArgumentHelp("Also scan this project folder.", valueName: "path"), completion: .directory)
    var project: String?

    @Flag(help: "Print JSON only.")
    var json = false

    static let singleValueOptions = ["--project"]
    func validate() throws { try requireValue(project, "--project") }
    var invocation: Invocation { .list(project: project, json: json) }
}

struct Health: AtlasCommand {
    static let configuration = CommandConfiguration(
        abstract: "Run library health checks.",
        discussion: """
            Prints findings grouped by severity (critical, warning, info). Works offline: update \
            checks are not run.
            """
    )

    @Option(parsing: .unconditional, help: ArgumentHelp("Also scan this project folder.", valueName: "path"), completion: .directory)
    var project: String?

    @Flag(help: "Print JSON only.")
    var json = false

    @Option(help: ArgumentHelp("Exit 1 when a finding of this severity or worse exists.", valueName: "severity"))
    var failOn: Severity?

    static let singleValueOptions = ["--project", "--fail-on"]
    func validate() throws { try requireValue(project, "--project") }
    var invocation: Invocation { .health(project: project, json: json, failOn: failOn) }
}

struct Check: AtlasCommand {
    static let configuration = CommandConfiguration(
        abstract: "Review skill folders for risky scripts, prompt injection and format problems.",
        discussion: """
            Finds every SKILL.md under the paths (the current folder by default) and runs the same \
            checks as the app’s Security tab. Meant for CI: use --format github in GitHub Actions \
            to annotate the pull request, and --sarif to upload results to code scanning.

            Exits 1 when a finding is at --fail-on or worse (critical by default). \
            These checks look for known patterns; a clean result doesn’t prove a skill is safe.
            """
    )

    @Argument(help: ArgumentHelp("Skill folders, or folders that contain them.", valueName: "path"), completion: .directory)
    var paths: [String] = []

    @Option(help: ArgumentHelp("Output on stdout.", valueName: "format"))
    var format: CheckFormat = .text

    @Option(help: ArgumentHelp("Exit 1 when a finding of this severity or worse exists.", valueName: "severity"))
    var failOn: Severity?

    @Flag(help: "Always exit 0 when the check ran, whatever it found.")
    var noFail = false

    @Option(parsing: .unconditional, help: ArgumentHelp("Also write a SARIF report to this file.", valueName: "path"), completion: .file())
    var sarif: String?

    static let singleValueOptions = ["--format", "--fail-on", "--sarif"]
    func validate() throws {
        try requireValue(sarif, "--sarif")
        if noFail, failOn != nil { throw ValidationError("--no-fail can’t be combined with --fail-on.") }
        if paths.contains(where: \.isEmpty) { throw ValidationError("A path can’t be empty.") }
    }
    var invocation: Invocation { .check(paths: paths, format: format, failOn: noFail ? nil : failOn ?? .critical, sarif: sarif) }
}

struct MCPServe: AtlasCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Run a Model Context Protocol server on stdin and stdout.",
        discussion: """
            Lets a coding agent search your skill library, read a skill, review a folder and run \
            health checks. It reads only: there are no tools that install, change or remove a \
            skill. Agents start it themselves; connect one in Skills Atlas → Settings → MCP, or \
            add “atlas mcp” as a stdio server in the agent’s settings.

            Without --project, the server also scans the folder the agent starts it in, unless \
            that is your home folder.

            Credentials in skill text are replaced with [redacted …], and one server returns at \
            most 100 skill files and sets of instructions (20 MB) through read_skill_file and \
            get_skill together. With --no-file-contents it returns no skill text at all: \
            no read_skill_file tool, no instructions in get_skill and no evidence in review_skill. \
            Use it for agents that approve read-only tools without asking.
            """
    )

    @Option(parsing: .unconditional, help: ArgumentHelp("Project folder to include in every scan.", valueName: "path"), completion: .directory)
    var project: String?

    @Flag(name: .customLong("no-file-contents"), help: "Return no skill text: no read_skill_file, instructions or finding evidence.")
    var noFileContents = false

    static let singleValueOptions = ["--project"]
    func validate() throws { try requireValue(project, "--project") }
    var invocation: Invocation { .mcp(project: project, fileContents: !noFileContents) }
}

struct Lock: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Verify or write a project's skills-atlas.lock.json.",
        subcommands: [Verify.self, Write.self]
    )

    struct Verify: AtlasCommand {
        static let configuration = CommandConfiguration(
            abstract: "Verify a project's skills-atlas.lock.json.",
            discussion: "Exits 1 on drift or when there is no lockfile. Changes nothing."
        )

        @Option(parsing: .unconditional, help: ArgumentHelp("The project folder.", valueName: "path"), completion: .directory)
        var project: String

        @Flag(help: "Print JSON only.")
        var json = false

        static let singleValueOptions = ["--project"]
        func validate() throws { try requireValue(project, "--project") }
        var invocation: Invocation { .lockVerify(project: project, json: json) }
    }

    struct Write: AtlasCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write a project's skills-atlas.lock.json.",
            discussion: """
                Writes skills-atlas.lock.json into the project folder, replacing an existing \
                lockfile. This is the only file it touches.
                """
        )

        @Option(parsing: .unconditional, help: ArgumentHelp("The project folder.", valueName: "path"), completion: .directory)
        var project: String

        static let singleValueOptions = ["--project"]
        func validate() throws { try requireValue(project, "--project") }
        var invocation: Invocation { .lockWrite(project: project) }
    }
}

struct Export: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Write library data to a file.",
        subcommands: [Inventory.self]
    )

    struct Inventory: AtlasCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write the library inventory to a file.",
            discussion: "Refuses to replace an existing file, and writes nothing else."
        )

        @Option(parsing: .unconditional, help: ArgumentHelp("File to create. Its folder must exist.", valueName: "path"), completion: .file())
        var output: String

        @Option(help: ArgumentHelp("Output format.", valueName: "format"))
        var format: OutputFormat = .json

        static let singleValueOptions = ["--output", "--format"]
        func validate() throws { try requireValue(output, "--output") }
        var invocation: Invocation { .exportInventory(output: output, format: format) }
    }
}

/// What the parser decided, before anything touches the disk.
enum ParseResult: Equatable, Sendable {
    case invocation(Invocation)
    /// Help, the version or a completion script: printed to stdout, exit 0.
    case output(String)
    /// A usage mistake, with usage text: printed to stderr, exit 2.
    case usageError(String)
}

enum InvocationParser {
    static func parse(_ arguments: [String]) -> ParseResult {
        if let unknown = unknownCommand(in: arguments) { return unknown }
        var command: ParsableCommand
        do {
            command = try Atlas.parseAsRoot(arguments)
        } catch {
            return result(for: error)
        }
        // ArgumentParser accepts a root flag after any subcommand; `--version` belongs to `atlas`
        // alone, so anywhere else it's an option the command doesn't have.
        if !(command is Atlas), occurrences(of: "--version", in: arguments) > 0 {
            let usage = (command as? AtlasCommand).map { type(of: $0) as ParsableCommand.Type } ?? Atlas.self
            return usageError("Unknown option '--version'", usage: usage)
        }
        switch command {
        case let leaf as AtlasCommand:
            if let repeated = type(of: leaf).singleValueOptions.first(where: { occurrences(of: $0, in: arguments) > 1 }) {
                return usageError("\(repeated) was given more than once.", usage: type(of: leaf))
            }
            return .invocation(leaf.invocation)
        // A group on its own does nothing. ArgumentParser would print help and exit 0, which
        // would let a script with a typo'd or missing subcommand pass silently.
        case let atlas as Atlas where atlas.version:
            guard arguments == ["--version"] else {
                return usageError("--version can’t be combined with other arguments.", usage: Atlas.self)
            }
            return .output("atlas \(Usage.version)")
        case is Atlas:
            return .usageError("Error: Missing command.\n\n" + Atlas.helpMessage().trimmingTrailingNewlines())
        case is Lock:
            return .usageError("Error: Missing subcommand for “lock”. Use verify or write.\n\n"
                + Atlas.helpMessage(for: Lock.self).trimmingTrailingNewlines())
        case is Export:
            return .usageError("Error: Missing subcommand for “export”. Use inventory.\n\n"
                + Atlas.helpMessage(for: Export.self).trimmingTrailingNewlines())
        default:
            // ArgumentParser's own commands, such as `atlas help lock write`. Running them only
            // throws the text to show.
            do {
                try command.run()
                return .output("")
            } catch {
                return result(for: error)
            }
        }
    }

    private static func result(for error: Error) -> ParseResult {
        let text = Atlas.fullMessage(for: error).trimmingTrailingNewlines()
        return Atlas.exitCode(for: error).isSuccess ? .output(text) : .usageError(text)
    }

    /// Formats a mistake found after parsing the same way ArgumentParser formats its own.
    private static func usageError(_ message: String, usage command: ParsableCommand.Type) -> ParseResult {
        let usage = Atlas.usageString(for: command)
        // The usage line starts with the command path ("atlas lock verify --project <path> …").
        let path = usage.split(separator: " ").prefix { !"-[<".contains($0.first ?? "-") }.joined(separator: " ")
        return .usageError("Error: \(message)\nUsage: \(usage)\n  See '\(path) --help' for more information.")
    }

    /// ArgumentParser reports a mistyped command as an “unexpected argument”; naming it as an
    /// unknown command, with the commands that do exist, says more plainly what went wrong.
    private static func unknownCommand(in arguments: [String]) -> ParseResult? {
        var group: ParsableCommand.Type = Atlas.self
        var path: [String] = []
        // `atlas help lock write` names commands the same way, so check the words after it too.
        let isHelp = arguments.first == "help"
        let words = isHelp ? Array(arguments.dropFirst()) : arguments
        for word in words {
            let subcommands = group.configuration.subcommands
            // ArgumentParser ignores words after a command it has help for; a script asking for
            // help on something that doesn't exist should hear about it.
            if isHelp, subcommands.isEmpty {
                return usageError("No help for “\(words.joined(separator: " "))”.", usage: Atlas.self)
            }
            guard !subcommands.isEmpty, !word.hasPrefix("-") else { return nil }
            guard let next = subcommands.first(where: { name(of: $0) == word }) else {
                let names = subcommands.map(name(of:))
                if path.isEmpty { return usageError("Unknown command “\(word)”. Use \(list(names)).", usage: group) }
                return usageError("Unknown subcommand “\((path + [word]).joined(separator: " "))”. Use \(list(names)).", usage: group)
            }
            group = next
            path.append(word)
        }
        return nil
    }

    private static func name(of command: ParsableCommand.Type) -> String {
        command.configuration.commandName ?? String(describing: command).lowercased()
    }

    private static func list(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " or " + names.last!
    }

    /// Counts `--name value` and `--name=value`, up to a `--` terminator.
    private static func occurrences(of name: String, in arguments: [String]) -> Int {
        arguments.prefix { $0 != "--" }.filter { $0 == name || $0.hasPrefix(name + "=") }.count
    }
}
