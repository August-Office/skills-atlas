import Foundation

/// Skills in any git repository, read with the system `git`.
///
/// Atlas clones with `--depth 1 --no-checkout`, so no working tree is ever created: files are read
/// straight from the object database with `ls-tree` and `cat-file --batch`. That means no checkout
/// hooks, filters, symlinks or submodules can run or materialise. On top of that every call sets
/// `core.hooksPath=/dev/null`, ignores system and global git config, allows only the https, ssh, git
/// and file transports (never `ext::`), disables credential prompts, and has a deadline.
public struct GitSource: SkillSource {
    public let url: String
    /// Branch or tag. Nil clones the default branch. `git clone --branch` doesn't accept commit SHAs.
    public let ref: String?
    public let git: URL
    public var timeout: Duration = .seconds(120)

    public init(url: String, ref: String? = nil, git: URL = URL(fileURLWithPath: "/usr/bin/git")) throws {
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isAllowed(url) else {
            throw AtlasError("Use an https://, ssh://, git@host:path or file:// git URL.")
        }
        if let ref, !GitHubReference.isSafeRef(ref) { throw AtlasError("“\(ref)” isn’t a valid branch or tag name.") }
        self.url = url
        self.ref = ref
        self.git = git
    }

    public var displayName: String { Self.redacted(url) }

    static func isAllowed(_ url: String) -> Bool {
        guard !url.isEmpty, url.count <= 2048, !url.hasPrefix("-"), !url.contains("::"),
              !url.contains(where: { $0.isNewline || $0 == "\0" }) else { return false }
        let lower = url.lowercased()
        if lower.hasPrefix("https://") || lower.hasPrefix("ssh://") || lower.hasPrefix("file://") { return true }
        if url.hasPrefix("/") { return true }
        return url.wholeMatch(of: /[A-Za-z0-9._-]+@[A-Za-z0-9.-]+:[A-Za-z0-9._\/~-]+/) != nil
    }

    /// The URL without any `user:password@` part, for receipts and messages.
    static func redacted(_ url: String) -> String {
        guard var components = URLComponents(string: url), components.scheme != nil, components.password != nil || components.user != nil,
              components.scheme?.lowercased() != "ssh" else { return url }
        components.user = nil
        components.password = nil
        return components.string ?? url
    }

    /// Checks that a real git is installed without triggering the Command Line Tools install prompt
    /// that `/usr/bin/git` shows when they're missing.
    public static func isGitAvailable(_ git: URL = URL(fileURLWithPath: "/usr/bin/git")) async -> Bool {
        guard FileManager.default.isExecutableFile(atPath: git.path) else { return false }
        guard git.path == "/usr/bin/git" else { return true }
        let result = try? await ProcessRunner.run(
            URL(fileURLWithPath: "/usr/bin/xcode-select"), arguments: ["-p"], environment: [:], timeout: .seconds(10)
        )
        return result?.status == 0
    }

    // MARK: - SkillSource

    public func list() async throws -> RemoteListing {
        let checkout = try await clone()
        defer { checkout.remove() }
        let entries = try await checkout.entries()
        let manifests = entries.filter { $0.type == "blob" && ($0.path == "SKILL.md" || $0.path.hasSuffix("/SKILL.md")) }
        let blobs = try await checkout.blobs(manifests.prefix(200).map(\.sha))
        var warnings: [String] = []
        if manifests.count > 200 { warnings.append("Showing the first 200 of \(manifests.count) skills.") }
        let date = try? await checkout.commitDate()
        let skills = manifests.prefix(200).map { entry -> RemoteSkill in
            let folder = entry.path == "SKILL.md" ? "" : String(entry.path.dropLast("/SKILL.md".count))
            var skill = remoteSkill(folder: folder, commit: checkout.commit,
                                    tree: entries.first { $0.type == "tree" && $0.path == folder }?.sha ?? (folder.isEmpty ? checkout.rootTree : nil))
            skill.lastUpdated = date
            if let data = blobs[entry.sha], let manifest = try? SkillManifest.read(data, fallback: skill.name) {
                skill.apply(manifest)
            }
            return skill
        }
        return RemoteListing(skills: skills, warnings: warnings, revision: checkout.commit)
    }

    public func stage(_ skill: RemoteSkill) async throws -> StagedPackage {
        guard case .git(_, let path) = skill.origin else { throw AtlasError("This skill doesn’t come from a git repository.") }
        return try await stage(path: path, remote: skill)
    }

    public func stage(path: String, remote: RemoteSkill? = nil) async throws -> StagedPackage {
        guard let path = GitHubReference.normalizedPath(path) else { throw AtlasError("“\(path)” isn’t a valid folder path.") }
        let checkout = try await clone()
        defer { checkout.remove() }
        let all = try await checkout.entries()
        let prefix = path.isEmpty ? "" : path + "/"
        let entries = all.filter { $0.path.hasPrefix(prefix) && $0.path.count > prefix.count }
        if let link = entries.first(where: { $0.mode == "120000" }) {
            throw AtlasError("“\(link.path)” is a link. Atlas installs regular files and folders only.")
        }
        if let module = entries.first(where: { $0.type == "commit" }) {
            throw AtlasError("“\(module.path)” is a git submodule. Atlas doesn’t download submodules.")
        }
        let files = entries.filter { $0.type == "blob" }
        guard files.contains(where: { $0.path == prefix + "SKILL.md" }) else {
            throw AtlasError("The folder “\(path.isEmpty ? "/" : path)” has no SKILL.md.")
        }
        guard files.count <= PackageLimits.maxDownloadFiles,
              files.reduce(0, { $0 + ($1.size ?? 0) }) <= PackageLimits.maxDownloadBytes
        else { throw AtlasError("This skill is too large to install.") }
        let blobs = try await checkout.blobs(files.map(\.sha))
        let tree = path.isEmpty ? checkout.rootTree : all.first { $0.type == "tree" && $0.path == path }?.sha
        var remote = remote ?? remoteSkill(folder: path, commit: checkout.commit, tree: tree)
        remote.lastUpdated = try? await checkout.commitDate()
        let provenance = ProvenanceRecord(kind: .git, repository: displayName, path: path, ref: ref,
                                          commit: checkout.commit, tree: tree)
        return try await StagedPackage.make(provenance: provenance, origin: displayName, remote: remote) { folder in
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for file in files {
                guard let data = blobs[file.sha], GitHash.blob(data) == file.sha else {
                    throw AtlasError("Atlas couldn’t read “\(file.path)” from the repository.")
                }
                try writeContained(data, path: String(file.path.dropFirst(prefix.count)), under: folder,
                                   executable: file.mode == "100755")
            }
        }
    }

    func remoteSkill(folder: String, commit: String?, tree: String?) -> RemoteSkill {
        let fallback = URL(string: url)?.deletingPathExtension().lastPathComponent ?? "skill"
        let name = folder.split(separator: "/").last.map(String.init) ?? fallback
        return RemoteSkill(
            id: "\(displayName)#\(folder)", name: name, repository: displayName, origin: .git(url: url, path: folder),
            provenance: ProvenanceRecord(kind: .git, repository: displayName, path: folder, ref: ref, commit: commit, tree: tree)
        )
    }

    // MARK: - git

    struct Checkout {
        let root: URL
        let repository: URL
        let source: GitSource
        let commit: String
        let rootTree: String

        func remove() { try? FileManager.default.removeItem(at: root) }

        struct Entry {
            let mode: String
            let type: String
            let sha: String
            let size: Int64?
            let path: String
        }

        func entries() async throws -> [Entry] {
            let output = try await source.run(["-C", repository.path, "ls-tree", "-r", "-t", "-l", "-z", "--full-tree", "HEAD"])
            return output.split(separator: 0).compactMap { record in
                let line = String(decoding: record, as: UTF8.self)
                guard let tab = line.firstIndex(of: "\t") else { return nil }
                let fields = line[..<tab].split(separator: " ", omittingEmptySubsequences: true)
                guard fields.count == 4 else { return nil }
                return Entry(mode: String(fields[0]), type: String(fields[1]), sha: String(fields[2]),
                             size: Int64(fields[3]), path: String(line[line.index(after: tab)...]))
            }
        }

        func blobs(_ shas: [String]) async throws -> [String: Data] {
            guard !shas.isEmpty else { return [:] }
            let input = Data(shas.joined(separator: "\n").appending("\n").utf8)
            let output = try await source.run(["-C", repository.path, "cat-file", "--batch"], input: input)
            var result: [String: Data] = [:]
            var index = output.startIndex
            while index < output.endIndex {
                guard let newline = output[index...].firstIndex(of: 10) else { break }
                let header = String(decoding: output[index..<newline], as: UTF8.self).split(separator: " ")
                index = output.index(after: newline)
                guard header.count == 3, header[1] == "blob", let size = Int(header[2]),
                      output.distance(from: index, to: output.endIndex) >= size else { continue }
                let end = output.index(index, offsetBy: size)
                result[String(header[0])] = Data(output[index..<end])
                index = min(output.index(after: end), output.endIndex)
            }
            return result
        }

        func commitDate() async throws -> Date? {
            let output = try await source.run(["-C", repository.path, "log", "-1", "--format=%cI", "HEAD"])
            let text = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return try? Date(text, strategy: .iso8601)
        }
    }

    func clone() async throws -> Checkout {
        guard await Self.isGitAvailable(git) else {
            throw AtlasError("Git isn’t available on this Mac. Install the Xcode Command Line Tools (xcode-select --install) to add skills from git URLs.")
        }
        let root = try makePrivateDirectory(prefix: "git")
        let repository = root.appending(path: "repo", directoryHint: .isDirectory)
        do {
            var arguments = ["clone", "--depth", "1", "--no-checkout", "--no-tags", "--single-branch", "--no-recurse-submodules", "--quiet"]
            if let ref { arguments += ["--branch", ref] }
            arguments += ["--", url, repository.path]
            _ = try await run(arguments, home: root)
            let commit = String(decoding: try await run(["-C", repository.path, "rev-parse", "HEAD"], home: root), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tree = String(decoding: try await run(["-C", repository.path, "rev-parse", "HEAD^{tree}"], home: root), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Checkout(root: root, repository: repository, source: self, commit: commit, rootTree: tree)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func run(_ arguments: [String], input: Data? = nil, home: URL? = nil) async throws -> Data {
        let hardening = [
            "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "core.symlinks=false",
            "-c", "credential.helper=", "-c", "submodule.recurse=false",
            "-c", "protocol.allow=never", "-c", "protocol.https.allow=always", "-c", "protocol.ssh.allow=always",
            "-c", "protocol.git.allow=always", "-c", "protocol.file.allow=always",
        ]
        var environment = [
            "PATH": "/usr/bin:/bin",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ASKPASS": "/usr/bin/false",
            "SSH_ASKPASS": "/usr/bin/false",
            "GIT_SSH_COMMAND": "ssh -o BatchMode=yes",
            "GIT_LFS_SKIP_SMUDGE": "1",
            "LC_ALL": "C",
        ]
        environment["HOME"] = (home ?? FileManager.default.temporaryDirectory).path
        if let agent = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] { environment["SSH_AUTH_SOCK"] = agent }
        let result = try await ProcessRunner.run(git, arguments: hardening + arguments, environment: environment,
                                                 input: input, timeout: timeout)
        guard result.status == 0 else {
            let message = result.errorOutput.split(separator: "\n").last.map(String.init) ?? "exit \(result.status)"
            throw AtlasError("git couldn’t read \(displayName): \(Self.redacted(message))")
        }
        return result.output
    }
}
