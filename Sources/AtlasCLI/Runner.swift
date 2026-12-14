import AtlasCore
import Foundation

/// Where output goes. Tests pass collectors; the tool passes stdout and stderr.
public struct Streams: Sendable {
    public var out: @Sendable (String) -> Void
    public var err: @Sendable (String) -> Void

    public init(out: @escaping @Sendable (String) -> Void, err: @escaping @Sendable (String) -> Void) {
        self.out = out
        self.err = err
    }

    public static let standard = Streams(
        out: { fputs($0 + "\n", stdout) },
        err: { fputs($0 + "\n", stderr) }
    )
}

/// How the tool gets its `Library`. Tests supply a fixture home.
public struct Environment: Sendable {
    public var home: URL
    public var libraryState: URL
    public var variables: [String: String]
    /// Where relative paths start, and the folder `atlas check` reports paths from.
    public var currentDirectory: URL

    public init(home: URL, libraryState: URL, variables: [String: String], currentDirectory: URL? = nil) {
        self.home = home
        self.libraryState = libraryState
        self.variables = variables
        self.currentDirectory = currentDirectory
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    }

    public static var current: Environment {
        Environment(
            home: FileManager.default.homeDirectoryForCurrentUser,
            libraryState: URL.applicationSupportDirectory.appending(path: "Skills Atlas"),
            variables: ProcessInfo.processInfo.environment
        )
    }
}

struct RuntimeFailure: Error { let message: String }

public enum AtlasCommandLine {
    /// Runs the tool and returns its exit code.
    public static func run(_ arguments: [String], streams: Streams = .standard, environment: Environment = .current) async -> Int32 {
        switch InvocationParser.parse(arguments) {
        case .usageError(let text):
            streams.err(text)
            return ExitCode.usage
        case .output(let text):
            streams.out(text)
            return ExitCode.success
        case .invocation(let invocation):
            do {
                return try await execute(invocation, streams: streams, environment: environment)
            } catch let failure as RuntimeFailure {
                streams.err("atlas: \(failure.message)")
            } catch {
                streams.err("atlas: \(error.localizedDescription)")
            }
            return ExitCode.runtime
        }
    }

    private static func execute(_ invocation: Invocation, streams: Streams, environment: Environment) async throws -> Int32 {
        switch invocation {
        case .list(let project, let json):
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            let catalog = await session.library.scan(project: try projectURL(project))
            // Scan problems go to stderr so stdout stays one document.
            for issue in catalog.issues {
                // Many messages don't name the file ("SKILL.md is missing."), so lead with the path.
                streams.err("atlas: warning: " + (issue.path.map { "\($0): " } ?? "") + issue.message)
            }
            let rows = Reports.rows(catalog.skills)
            streams.out(json ? Format.listJSON(rows) : Format.listText(rows))
            return ExitCode.success

        case .health(let project, let json, let failOn):
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            let catalog = await session.library.scan(project: try projectURL(project))
            let report = try await session.library.health(for: catalog, context: HealthContext(installedAgents: session.library.installedAgents()))
            let summary = Reports.summary(report)
            streams.out(json ? Format.json(summary) : Format.healthText(summary))
            if let failOn {
                let count = summary.count(atLeast: failOn)
                if count > 0 {
                    streams.err("atlas: \(count) finding\(count == 1 ? "" : "s") at \(failOn.name) or worse.")
                    return ExitCode.checkFailed
                }
            }
            return ExitCode.success

        case .lockVerify(let project, let json):
            let root = try projectURL(project)!
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            let present = try await session.library.readLockfile(project: root) != nil
            let report = present ? try await session.library.verifyLockfile(project: root) : nil
            let summary = Reports.lock(project: root, lockfilePresent: present, report: report)
            streams.out(json ? Format.json(summary) : Format.lockText(summary))
            return summary.drift ? ExitCode.checkFailed : ExitCode.success

        case .lockWrite(let project):
            let root = try projectURL(project)!
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            let existing = try await session.library.readLockfile(project: root)
            let lockfile = try await session.library.generateLockfile(project: root)
            let url = try await session.library.writeLockfile(lockfile, project: root, replacing: existing)
            streams.out("Wrote \(url.path) (\(lockfile.skills.count) skill\(lockfile.skills.count == 1 ? "" : "s")).")
            return ExitCode.success

        case .exportInventory(let output, let format):
            let target = resolve(output)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory) {
                throw RuntimeFailure(message: isDirectory.boolValue
                    ? "\(target.path) is a folder. Give --output a file path."
                    : "\(target.path) already exists. atlas won’t replace it.")
            }
            let parent = target.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw RuntimeFailure(message: "The folder \(parent.path) doesn’t exist.")
            }
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            let catalog = await session.library.scan(projects: [])
            let inventory = LibraryInventory(catalog, registry: session.registry)
            let data = format == .json ? try inventory.json() : Data(inventory.markdown().utf8)
            do { try data.write(to: target, options: .withoutOverwriting) }
            catch { throw RuntimeFailure(message: "Couldn’t write \(target.path). \(error.localizedDescription)") }
            streams.out("Wrote \(target.path) (\(catalog.skills.count) skills).")
            return ExitCode.success

        case .check(let paths, let format, let failOn, let sarif):
            let base = environment.currentDirectory.standardizedFileURL
            let roots = (paths.isEmpty ? ["."] : paths).map { resolve($0, from: base) }
            let sarifURL = sarif.map { resolve($0, from: base) }
            if let sarifURL {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: sarifURL.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    throw RuntimeFailure(message: "\(sarifURL.path) is a folder. Give --sarif a file path.")
                }
            }
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            let report = await CheckRunner.run(paths: roots, base: base, library: session.library)
            switch format {
            case .text: streams.out(Format.checkText(report))
            case .json: streams.out(Format.json(report))
            case .github: streams.out(Format.checkGitHub(report))
            case .sarif: streams.out(Format.checkSARIF(report))
            }
            if let sarifURL {
                // Replaced on each run: CI writes the same report file every time.
                do { try Data(Format.checkSARIF(report).utf8).write(to: sarifURL, options: .atomic) }
                catch { throw RuntimeFailure(message: "Couldn’t write \(sarifURL.path). \(error.localizedDescription)") }
            }
            // A path that doesn't exist or holds no skill is a mistake in the script; passing
            // would hide it, so it fails the run even when other paths were checked.
            if !report.errors.isEmpty {
                // Errors name paths from the repository. In Actions, the runner reads workflow
                // commands from stderr too, so a crafted folder name mustn't be able to start a line.
                let message = report.errors.joined(separator: " ")
                throw RuntimeFailure(message: format == .github ? Format.data(message) : message)
            }
            if let failOn {
                let count = report.count(atLeast: failOn)
                if count > 0 {
                    streams.err("atlas: \(count) finding\(count == 1 ? "" : "s") at \(failOn.name) or worse.")
                    return ExitCode.checkFailed
                }
            }
            return ExitCode.success

        case .mcp(let project, let fileContents):
            let defaultProject = try projectURL(project) ?? AtlasMCPServer.defaultProject(environment)
            let session = await ReadOnlySession(environment, streams: streams)
            defer { session.finish() }
            // Agents often stop a server with a signal rather than by closing stdin. Remove the
            // session's scratch copy of Atlas's state either way.
            // A client that closes its end mid-reply must not kill the server outright with
            // SIGPIPE: the write fails with EPIPE instead, the server ends and the cleanup runs.
            signal(SIGPIPE, SIG_IGN)
            let signals = [SIGTERM, SIGINT, SIGHUP].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler {
                    session.finish()
                    exit(128 + number)
                }
                source.resume()
                return source
            }
            defer { signals.forEach { $0.cancel() } }
            try await AtlasMCPServer(library: session.library, registry: session.registry, defaultProject: defaultProject,
                                     fileContents: fileContents)
                .runOverStandardIO()
            return ExitCode.success
        }
    }

    static func resolve(_ path: String, from base: URL) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appending(path: expanded)
        return url.standardizedFileURL
    }

    static func resolve(_ path: String) -> URL {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: false).standardizedFileURL
    }

    static func projectURL(_ path: String?) throws -> URL? {
        guard let path else { return nil }
        let url = resolve(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw RuntimeFailure(message: "\(url.path) isn’t a folder.")
        }
        return URL(fileURLWithPath: url.path, isDirectory: true)
    }
}

/// A `Library` whose state folder is a throwaway copy of the real one. Scanning updates the
/// install history (when a skill was first seen), and the tool must not change the app's files,
/// so those writes land in the copy and are deleted afterwards. Receipts and custom agent settings
/// are read from the copy.
final class ReadOnlySession: Sendable {
    let library: Library
    let registry = AgentRegistry()
    private let folder: URL

    init(_ environment: Environment, streams: Streams) async {
        folder = FileManager.default.temporaryDirectory.appending(path: "atlas-cli-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let history = environment.libraryState.appending(path: "catalog.json")
        if FileManager.default.fileExists(atPath: history.path) {
            try? FileManager.default.copyItem(at: history, to: folder.appending(path: "catalog.json"))
        }
        let settings = environment.libraryState.appending(path: "agents.json")
        if FileManager.default.fileExists(atPath: settings.path) {
            do {
                try FileManager.default.copyItem(at: settings, to: folder.appending(path: "agents.json"))
            } catch {
                streams.err("atlas: warning: Couldn’t read agent settings. \(error.localizedDescription)")
            }
        }
        // The copied catalog can refer to live staging folders owned by the app.
        library = Library(home: environment.home, stateDirectory: folder, environment: environment.variables,
                          registry: registry, allowPackageRecovery: false)
        if let problem = await library.loadAgentSettings() {
            streams.err("atlas: warning: \(problem.localizedDescription)")
        }
    }

    func finish() { try? FileManager.default.removeItem(at: folder) }
}

extension String {
    func trimmingTrailingNewlines() -> String {
        var text = self
        while text.hasSuffix("\n") { text.removeLast() }
        return text
    }
}
