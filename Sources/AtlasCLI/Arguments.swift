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

/// How `atlas check` prints its report on stdout.
public enum CheckFormat: String, Sendable, CaseIterable {
    case text, json
    /// GitHub Actions workflow commands, which show each finding on the pull request's diff.
    case github
    /// SARIF 2.1.0, for GitHub code scanning and other tools that read static-analysis results.
    case sarif
}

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
    case list(project: String?, json: Bool)
    case health(project: String?, json: Bool, failOn: Severity?)
    case lockVerify(project: String, json: Bool)
    case lockWrite(project: String)
    case exportInventory(output: String, format: OutputFormat)
    case check(paths: [String], format: CheckFormat, failOn: Severity?, sarif: String?)
    case mcp(project: String?, fileContents: Bool)
}
