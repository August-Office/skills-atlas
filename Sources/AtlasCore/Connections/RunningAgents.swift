import Darwin
import Foundation

/// One process, as far as Atlas needs to recognise an agent: its executable and first arguments.
public struct RunningProcess: Equatable, Sendable {
    public let path: String
    public let arguments: [String]

    public init(path: String, arguments: [String]) {
        self.path = path
        self.arguments = arguments
    }
}

/// Best-effort check for agents that are running now, so Atlas can warn before changing settings
/// an agent may rewrite. Reads process paths and arguments of this user's processes only. It never
/// signals, stops or attaches to anything.
public struct RunningAgents: Sendable {
    let list: @Sendable () -> [RunningProcess]

    public init(list: @escaping @Sendable () -> [RunningProcess]) {
        self.list = list
    }

    /// This Mac's processes, through libproc and `KERN_PROCARGS2`.
    public static let system = RunningAgents { SystemProcesses.list() }
    public static let none = RunningAgents { [] }

    /// The clients with at least one matching process.
    public func running(among clients: [MCPClient] = MCPClient.all) -> Set<Agent> {
        let processes = list()
        return Set(clients.filter { client in processes.contains { Self.matches(client, $0) } }.map(\.agent))
    }

    static func matches(_ client: MCPClient, _ process: RunningProcess) -> Bool {
        let path = process.path
        let name = (path as NSString).lastPathComponent
        let invoked = process.arguments.first.map { ($0 as NSString).lastPathComponent } ?? ""
        /// A Node.js process running one of the agent's packages.
        func node(running packages: [String]) -> Bool {
            guard name == "node" || name == "bun" || name.hasPrefix("node") else { return false }
            return process.arguments.dropFirst().contains { argument in packages.contains { argument.contains($0) } }
        }
        func app(_ bundle: String) -> Bool { path.contains("/\(bundle).app/Contents/MacOS/") }
        switch client.agent {
        case .claude:
            // The native install runs ~/.local/share/claude/versions/<version>; npm runs node.
            return name == "claude" || invoked == "claude" || path.contains("/claude/versions/")
                || node(running: ["@anthropic-ai/claude-code", "claude-code/cli.js"])
        case .codex:
            return name == "codex" || invoked == "codex" || app("Codex")
                || node(running: ["@openai/codex"])
        case .cursor:
            return app("Grok Build") || app("Cursor")
        case .gemini:
            return name == "gemini" || invoked == "gemini" || node(running: ["@google/gemini-cli"])
        case .devin:
            return name == "devin" || invoked == "devin" || app("Devin") || app("Windsurf")
        default:
            return false
        }
    }
}

enum SystemProcesses {
    /// Arguments past this many aren't needed to recognise an agent.
    static let maxArguments = 8

    static func list() -> [RunningProcess] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = pids.withUnsafeMutableBytes { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count))
        }
        guard count > 0 else { return [] }
        let uid = getuid()
        var result: [RunningProcess] = []
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_uid == uid else { continue }
            var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard length > 0 else { continue }
            let path = String(decoding: buffer.prefix(Int(length)).prefix { $0 != 0 }, as: UTF8.self)
            result.append(RunningProcess(path: path, arguments: arguments(of: pid)))
        }
        return result
    }

    /// argv from `KERN_PROCARGS2`: an argc, the executable path, padding, then argc strings.
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return [] }
        return parseProcArgs(Array(bytes.prefix(size)))
    }

    static func parseProcArgs(_ bytes: [UInt8]) -> [String] {
        let header = MemoryLayout<Int32>.size
        guard bytes.count > header else { return [] }
        let argc = bytes.prefix(header).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard argc > 0 else { return [] }
        var index = header
        // Skip the executable path and the NUL padding after it.
        while index < bytes.count, bytes[index] != 0 { index += 1 }
        while index < bytes.count, bytes[index] == 0 { index += 1 }
        var arguments: [String] = []
        while index < bytes.count, arguments.count < min(Int(argc), maxArguments) {
            let start = index
            while index < bytes.count, bytes[index] != 0 { index += 1 }
            arguments.append(String(decoding: bytes[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments
    }
}
