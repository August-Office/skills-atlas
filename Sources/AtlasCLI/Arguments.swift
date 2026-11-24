import Foundation

/// Exit codes of the `atlas` tool.
public enum ExitCode {
    public static let success: Int32 = 0
    /// A check failed: lockfile drift, or findings at or above `--fail-on`.
    public static let checkFailed: Int32 = 1
    public static let usage: Int32 = 2
    /// The tool could not do its work: an unreadable folder, a write that failed.
    public static let runtime: Int32 = 3
}

public enum OutputFormat: String, Sendable { case json, markdown }

public enum Severity: Int, Comparable, Sendable, CaseIterable {
    case info, warning, critical

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var name: String {
        switch self {
        case .info: "info"
        case .warning: "warning"
        case .critical: "critical"
        }
    }

    public init?(name: String) {
        guard let match = Self.allCases.first(where: { $0.name == name.lowercased() }) else { return nil }
        self = match
    }
}

/// What the person asked for, after parsing. Contains no paths resolved against the disk.
public enum Invocation: Equatable, Sendable {
    case help(HelpTopic)
    case version
    case list(project: String?, json: Bool)
    case health(project: String?, json: Bool, failOn: Severity?)
    case lockVerify(project: String, json: Bool)
    case lockWrite(project: String)
    case exportInventory(output: String, format: OutputFormat)
}

public enum HelpTopic: String, Equatable, Sendable {
    case general = ""
    case list, health, lock
    case lockVerify = "lock verify"
    case lockWrite = "lock write"
    case export
    case exportInventory = "export inventory"
}

/// A usage mistake. `topic` picks the usage text printed after the message.
public struct UsageError: Error, Equatable, Sendable {
    public let message: String
    public let topic: HelpTopic
    public init(_ message: String, topic: HelpTopic = .general) {
        self.message = message
        self.topic = topic
    }
}

private struct FlagSpec {
    /// Flags that take a value, then flags that don't.
    var valued: Set<String>
    var switches: Set<String>
}

private struct ParsedFlags {
    var values: [String: String] = [:]
    var switches: Set<String> = []
    var wantsHelp = false
}

public enum ArgumentParser {
    public static func parse(_ arguments: [String]) -> Result<Invocation, UsageError> {
        do { return .success(try parseOrThrow(arguments)) }
        catch let error as UsageError { return .failure(error) }
        catch { return .failure(UsageError("\(error)")) }
    }

    private static func parseOrThrow(_ arguments: [String]) throws -> Invocation {
        guard let first = arguments.first else { throw UsageError("Missing command.") }
        if first == "--version" { return .version }
        if first == "--help" || first == "-h" || first == "help" {
            if first == "help", arguments.count > 1 { return .help(try topic(for: Array(arguments.dropFirst()))) }
            return .help(.general)
        }
        if first.hasPrefix("-") { throw UsageError("Unknown option “\(first)”.") }

        let rest = Array(arguments.dropFirst())
        switch first {
        case "list":
            let flags = try parseFlags(rest, FlagSpec(valued: ["--project"], switches: ["--json"]), topic: .list)
            if flags.wantsHelp { return .help(.list) }
            return .list(project: flags.values["--project"], json: flags.switches.contains("--json"))
        case "health":
            let flags = try parseFlags(rest, FlagSpec(valued: ["--project", "--fail-on"], switches: ["--json"]), topic: .health)
            if flags.wantsHelp { return .help(.health) }
            var failOn: Severity?
            if let value = flags.values["--fail-on"] {
                guard let severity = Severity(name: value) else {
                    throw UsageError("Invalid severity “\(value)” for --fail-on. Use info, warning or critical.", topic: .health)
                }
                failOn = severity
            }
            return .health(project: flags.values["--project"], json: flags.switches.contains("--json"), failOn: failOn)
        case "lock":
            guard let sub = rest.first else { throw UsageError("Missing subcommand for “lock”. Use verify or write.", topic: .lock) }
            if sub == "--help" || sub == "-h" { return .help(.lock) }
            let tail = Array(rest.dropFirst())
            switch sub {
            case "verify":
                let flags = try parseFlags(tail, FlagSpec(valued: ["--project"], switches: ["--json"]), topic: .lockVerify)
                if flags.wantsHelp { return .help(.lockVerify) }
                guard let project = flags.values["--project"] else { throw UsageError("lock verify needs --project <path>.", topic: .lockVerify) }
                return .lockVerify(project: project, json: flags.switches.contains("--json"))
            case "write":
                let flags = try parseFlags(tail, FlagSpec(valued: ["--project"], switches: []), topic: .lockWrite)
                if flags.wantsHelp { return .help(.lockWrite) }
                guard let project = flags.values["--project"] else { throw UsageError("lock write needs --project <path>.", topic: .lockWrite) }
                return .lockWrite(project: project)
            default:
                throw UsageError("Unknown subcommand “lock \(sub)”. Use verify or write.", topic: .lock)
            }
        case "export":
            guard let sub = rest.first else { throw UsageError("Missing subcommand for “export”. Use inventory.", topic: .export) }
            if sub == "--help" || sub == "-h" { return .help(.export) }
            guard sub == "inventory" else { throw UsageError("Unknown subcommand “export \(sub)”. Use inventory.", topic: .export) }
            let flags = try parseFlags(Array(rest.dropFirst()), FlagSpec(valued: ["--output", "--format"], switches: []), topic: .exportInventory)
            if flags.wantsHelp { return .help(.exportInventory) }
            guard let output = flags.values["--output"] else { throw UsageError("export inventory needs --output <path>.", topic: .exportInventory) }
            var format = OutputFormat.json
            if let value = flags.values["--format"] {
                guard let parsed = OutputFormat(rawValue: value.lowercased()) else {
                    throw UsageError("Invalid format “\(value)”. Use json or markdown.", topic: .exportInventory)
                }
                format = parsed
            }
            return .exportInventory(output: output, format: format)
        default:
            throw UsageError("Unknown command “\(first)”.")
        }
    }

    private static func topic(for words: [String]) throws -> HelpTopic {
        let joined = words.joined(separator: " ")
        guard let topic = HelpTopic(rawValue: joined) else { throw UsageError("No help for “\(joined)”.") }
        return topic
    }

    private static func parseFlags(_ tokens: [String], _ spec: FlagSpec, topic: HelpTopic) throws -> ParsedFlags {
        var result = ParsedFlags()
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            index += 1
            if token == "--help" || token == "-h" { result.wantsHelp = true; continue }
            guard token.hasPrefix("--") else {
                throw UsageError(token.hasPrefix("-") ? "Unknown option “\(token)”." : "Unexpected argument “\(token)”.", topic: topic)
            }
            let name: String
            var inline: String?
            if let equals = token.firstIndex(of: "=") {
                name = String(token[..<equals])
                inline = String(token[token.index(after: equals)...])
            } else {
                name = token
            }
            if spec.valued.contains(name) {
                guard result.values[name] == nil else { throw UsageError("\(name) was given more than once.", topic: topic) }
                if let inline {
                    result.values[name] = inline
                } else {
                    guard index < tokens.count, !tokens[index].hasPrefix("--") else {
                        throw UsageError("\(name) needs a value.", topic: topic)
                    }
                    result.values[name] = tokens[index]
                    index += 1
                }
                if result.values[name]?.isEmpty == true { throw UsageError("\(name) needs a value.", topic: topic) }
            } else if spec.switches.contains(name) {
                guard inline == nil else { throw UsageError("\(name) doesn’t take a value.", topic: topic) }
                result.switches.insert(name)
            } else {
                throw UsageError("Unknown option “\(name)”.", topic: topic)
            }
        }
        return result
    }
}
