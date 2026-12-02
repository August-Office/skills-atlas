import Darwin
import Foundation

/// Agent folder variables from the person's login shell. An app opened from the Finder doesn't
/// inherit what `~/.zshrc` exports, so `CODEX_HOME` set there would otherwise be invisible and Atlas
/// would edit the wrong settings file.
///
/// Atlas runs the login shell once per launch, only when it's listed in /etc/shells, with a
/// minimal environment, no input and a 3 second limit. It asks for these three variables and keeps
/// only absolute paths to folders that exist.
public enum ShellEnvironment {
    public static let variables = ["CLAUDE_CONFIG_DIR", "CODEX_HOME", "GEMINI_CLI_HOME", "XDG_CONFIG_HOME"]
    static let timeout: Duration = .seconds(3)
    static let outputLimit = 64 * 1024

    /// The values found, by variable name. Computed once per process.
    public static func values() async -> [String: String] { await cached.value }

    private static let cached = Task<[String: String], Never> { await load() }

    static func load() async -> [String: String] {
        guard let shell = loginShell() else { return [:] }
        let marker = "ATLAS-ENV-\(UUID().uuidString)"
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let user = NSUserName()
        let environment = [
            "HOME": home, "USER": user, "LOGNAME": user, "SHELL": shell,
            "TERM": "dumb", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"
        ]
        guard let result = try? await ProcessRunner.run(
            URL(fileURLWithPath: shell), arguments: ["-i", "-l", "-c", script(marker: marker)],
            environment: environment, directory: URL(fileURLWithPath: home, isDirectory: true),
            timeout: timeout, outputLimit: outputLimit
        ), result.status == 0 else { return [:] }
        return accepted(parse(result.output, marker: marker))
    }

    /// `/usr/bin/printf`, not a shell builtin, so every shell prints NUL-separated fields the same way.
    static func script(marker: String) -> String {
        let fields = variables.map { "\"$\($0)\"" }.joined(separator: " ")
        return "/usr/bin/printf '%s\\0' '\(marker)' \(fields) '\(marker)'"
    }

    /// The fields between the two markers. Startup files may print anything before or after.
    static func parse(_ output: Data, marker: String) -> [String: String] {
        let fields = output.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        // Startup output can run straight into the first marker, with no NUL between them.
        guard let start = fields.firstIndex(where: { $0.hasSuffix(marker) }),
              fields.count > start + variables.count + 1,
              fields[start + variables.count + 1] == marker
        else { return [:] }
        var values: [String: String] = [:]
        for (offset, name) in variables.enumerated() where !fields[start + 1 + offset].isEmpty {
            values[name] = fields[start + 1 + offset]
        }
        return values
    }

    /// Absolute paths to existing folders only, with no control characters.
    static func accepted(_ values: [String: String], isFolder: (String) -> Bool = Self.isFolder) -> [String: String] {
        values.filter { _, value in
            value.hasPrefix("/") && !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } && isFolder(value)
        }
    }

    static func isFolder(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The account's shell from the user database, or `$SHELL`, when /etc/shells lists it.
    static func loginShell(allowed: Set<String>? = nil) -> String? {
        var shell: String?
        if let entry = getpwuid(getuid()), let pointer = entry.pointee.pw_shell {
            shell = String(cString: pointer)
        }
        if shell?.isEmpty ?? true { shell = ProcessInfo.processInfo.environment["SHELL"] }
        guard let shell, shell.hasPrefix("/") else { return nil }
        return (allowed ?? listedShells()).contains(shell) ? shell : nil
    }

    static func listedShells() -> Set<String> {
        guard let text = try? String(contentsOfFile: "/etc/shells", encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") })
    }
}
