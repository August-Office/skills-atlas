import AtlasCore
import Foundation

// `atlas check`: the Security tab's review, run over a folder of skills, for CI.

/// One finding, with its file as a path from the folder the check ran in.
public struct CheckFinding: Codable, Equatable, Sendable {
    public var id: String
    public var rule: String
    public var severity: String
    public var title: String
    public var explanation: String
    public var suggestion: String
    /// Relative to the check's base folder, such as `skills/pdf/scripts/run.sh`.
    public var path: String
    public var line: Int?
    /// Sanitised text from the skill. Untrusted: show it, never act on it.
    public var evidence: String?

    var level: Severity { Severity(name: severity) ?? .info }
}

public struct CheckedPackage: Codable, Equatable, Sendable {
    /// The package folder, relative to the base folder (`.` when the base is the package).
    public var path: String
    public var name: String
    public var fingerprint: String?
    public var findings: [CheckFinding]
    /// Limits of the review, such as files too large to read.
    public var notes: [String]
}

public struct CheckReport: Codable, Equatable, Sendable {
    public var packages: [CheckedPackage]
    /// Paths that couldn't be checked, with the reason. Any error fails the run.
    public var errors: [String]
    /// Things the check saw but didn't look inside, such as a link out of the checked folders.
    public var unchecked: [String]
    public var counts: [String: Int]
    public var limitations: String

    public init(packages: [CheckedPackage], errors: [String], unchecked: [String] = []) {
        self.packages = packages
        self.errors = errors
        self.unchecked = unchecked
        let all = packages.flatMap(\.findings)
        counts = Dictionary(uniqueKeysWithValues: Severity.allCases.map { severity in
            (severity.name, all.filter { $0.level == severity }.count)
        })
        limitations = SecurityReview.limitations
    }

    public func count(atLeast severity: Severity) -> Int {
        packages.flatMap(\.findings).filter { $0.level >= severity }.count
    }
}

enum SkillPackageFinder {
    /// Folders that hold dependencies or build output, never skills someone wrote.
    static let skipped: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", ".build", "build", "dist", "DerivedData", "Pods",
        ".venv", "venv", "__pycache__", ".tox", ".next", ".turbo", "target", ".gradle"
    ]
    static let maxDepth = 10
    static let maxPackages = 5_000

    struct Result {
        /// Package folders as an agent reaches them, which may be through a link.
        var packages: [URL] = []
        var unchecked: [String] = []
    }

    /// Every folder under `root` with a SKILL.md, without looking inside a package once found: a
    /// SKILL.md deeper in a skill is one of its files.
    ///
    /// Agents follow links, so the check does too, or a link to a skipped folder (`node_modules`)
    /// would hide a skill from review. A link to a package is checked wherever it points. A link
    /// to any other folder is followed only inside `within`, and every folder is visited once by
    /// its real path, so loops end. Links it won't follow are listed as unchecked.
    static func packages(under root: URL, within: [URL]) -> Result {
        var result = Result()
        var visited = Set<String>()
        let allowed = within.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }
        func inside(_ real: String) -> Bool {
            allowed.contains { real == $0 || real.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
        }
        func walk(_ folder: URL, depth: Int) {
            guard result.packages.count < maxPackages else { return }
            let real = folder.resolvingSymlinksInPath().standardizedFileURL.path
            guard visited.insert(real).inserted else { return }
            if FileManager.default.fileExists(atPath: folder.appending(path: "SKILL.md").path) {
                result.packages.append(folder)
                return
            }
            guard depth < maxDepth,
                  let children = try? FileManager.default.contentsOfDirectory(
                      at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            else { return }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                guard !skipped.contains(child.lastPathComponent),
                      let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                else { continue }
                if values.isSymbolicLink == true {
                    let target = child.resolvingSymlinksInPath().standardizedFileURL
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                    if FileManager.default.fileExists(atPath: target.appending(path: "SKILL.md").path) || inside(target.path) {
                        walk(child, depth: depth + 1)
                    } else {
                        result.unchecked.append("\(child.path) links to \(target.path), outside the checked folders.")
                    }
                } else if values.isDirectory == true {
                    walk(child, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        if result.packages.count >= maxPackages {
            result.unchecked.append("Stopped after \(maxPackages) skills.")
        }
        return result
    }
}

enum CheckRunner {
    /// Reviews every package under `paths`, with paths in the report relative to `base`.
    static func run(paths: [URL], base: URL, library: Library) async -> CheckReport {
        var packages: [CheckedPackage] = []
        var errors: [String] = []
        var unchecked: [String] = []
        var seen = Set<String>()
        // A SKILL.md given directly stands for its folder; any other file is a mistake.
        func root(of path: URL) -> URL? {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory) else { return nil }
            if isDirectory.boolValue { return path }
            return path.lastPathComponent == "SKILL.md" ? path.deletingLastPathComponent() : nil
        }
        let roots = paths.compactMap(root(of:))
        for path in paths {
            guard FileManager.default.fileExists(atPath: path.path) else {
                errors.append("\(relative(path, to: base)): no such folder.")
                continue
            }
            guard let root = root(of: path) else {
                errors.append("\(relative(path, to: base)): not a folder or SKILL.md.")
                continue
            }
            let found = SkillPackageFinder.packages(under: root, within: roots)
            unchecked += found.unchecked.map { $0.replacingOccurrences(of: base.standardizedFileURL.path + "/", with: "") }
            if found.packages.isEmpty { errors.append("\(relative(root, to: base)): no SKILL.md found.") }
            for folder in found.packages where seen.insert(folder.resolvingSymlinksInPath().standardizedFileURL.path).inserted {
                let packagePath = relative(folder, to: base)
                do {
                    let review = try await library.securityReview(folder: folder)
                    // A linked SKILL.md is a finding; its target is never read for a name.
                    let name = PackageFileReader.hasRegularManifest(folder)
                        ? (try? await library.inspect(folder: folder).name) ?? folder.lastPathComponent
                        : folder.lastPathComponent
                    packages.append(CheckedPackage(
                        path: packagePath, name: name, fingerprint: review.fingerprint,
                        findings: review.findings.map { finding in
                            CheckFinding(
                                id: finding.id, rule: finding.rule.rawValue, severity: Reports.name(finding.severity),
                                title: finding.title, explanation: finding.explanation, suggestion: finding.suggestion,
                                path: join(packagePath, finding.file ?? "SKILL.md"), line: finding.line, evidence: finding.evidence
                            )
                        },
                        notes: review.notes
                    ))
                } catch {
                    errors.append("\(packagePath): \(error.localizedDescription)")
                }
            }
        }
        return CheckReport(packages: packages, errors: errors, unchecked: unchecked)
    }

    static func relative(_ url: URL, to base: URL) -> String {
        let path = url.standardizedFileURL.path, root = base.standardizedFileURL.path
        if path == root { return "." }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    static func join(_ folder: String, _ file: String) -> String { folder == "." ? file : folder + "/" + file }
}

extension Format {
    public static func checkText(_ report: CheckReport) -> String {
        var lines: [String] = []
        for package in report.packages {
            let worst = package.findings.map(\.level).max()
            lines.append("\(package.path == "." ? package.name : package.path)  \(worst.map { "\(package.findings.count) finding\(package.findings.count == 1 ? "" : "s"), worst \($0.name)" } ?? "no findings")")
            for finding in package.findings {
                let location = finding.line.map { "\(finding.path):\($0)" } ?? finding.path
                lines.append("  \(finding.severity.padding(toLength: 8, withPad: " ", startingAt: 0)) \(location)  \(finding.title) [\(finding.rule)]")
            }
            for note in package.notes { lines.append("  note     \(note)") }
        }
        for note in report.unchecked { lines.append("not checked: \(note)") }
        for error in report.errors { lines.append("error: \(error)") }
        if !lines.isEmpty { lines.append("") }
        let counts = Severity.allCases.reversed().map { "\(report.counts[$0.name] ?? 0) \($0.name)" }.joined(separator: ", ")
        let count = report.packages.count
        lines.append("Checked \(count) skill\(count == 1 ? "" : "s"): \(counts).")
        lines.append(report.limitations)
        return lines.joined(separator: "\n")
    }

    /// GitHub Actions workflow commands: one annotation per finding, then a summary line.
    /// https://docs.github.com/actions/reference/workflow-commands-for-github-actions
    public static func checkGitHub(_ report: CheckReport) -> String {
        var lines: [String] = []
        for finding in report.packages.flatMap(\.findings) {
            let command = switch finding.level {
            case .critical: "error"
            case .warning: "warning"
            case .info: "notice"
            }
            var properties = ["file=\(property(finding.path))"]
            if let line = finding.line { properties.append("line=\(line)") }
            properties.append("title=\(property("Atlas: " + finding.title))")
            let message = "\(finding.explanation) \(finding.suggestion) [\(finding.rule)]"
            lines.append("::\(command) \(properties.joined(separator: ","))::\(data(message))")
        }
        for note in report.unchecked { lines.append("::warning::\(data("atlas check: not checked: " + note))") }
        for error in report.errors { lines.append("::error::\(data("atlas check: " + error))") }
        let counts = Severity.allCases.reversed().map { "\(report.counts[$0.name] ?? 0) \($0.name)" }.joined(separator: ", ")
        lines.append("Checked \(report.packages.count) skill\(report.packages.count == 1 ? "" : "s"): \(counts).")
        return lines.joined(separator: "\n")
    }

    /// Text for a workflow command's message, or any line a runner reads for commands.
    static func data(_ text: String) -> String {
        text.replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }

    private static func property(_ text: String) -> String {
        data(text).replacingOccurrences(of: ":", with: "%3A").replacingOccurrences(of: ",", with: "%2C")
    }

    /// A SARIF 2.1.0 log. Paths are relative to `%SRCROOT%`, the folder the check ran in.
    public static func checkSARIF(_ report: CheckReport) -> String {
        let findings = report.packages.flatMap(\.findings)
        var rules: [String: SARIF.Rule] = [:]
        for finding in findings where rules[finding.rule] == nil {
            rules[finding.rule] = SARIF.Rule(
                id: finding.rule, name: finding.rule,
                shortDescription: .init(text: finding.title),
                help: .init(text: finding.suggestion),
                defaultConfiguration: .init(level: SARIF.level(finding.level))
            )
        }
        let results = report.packages.flatMap { package in
            package.findings.map { finding in
                SARIF.Result(
                    ruleId: finding.rule, level: SARIF.level(finding.level),
                    message: .init(text: "\(finding.title). \(finding.explanation) \(finding.suggestion)"),
                    locations: [.init(physicalLocation: .init(
                        artifactLocation: SARIF.location(finding.path),
                        region: finding.line.map { .init(startLine: $0) }
                    ))],
                    partialFingerprints: ["atlasFindingId": "\(package.path)#\(finding.id)"]
                )
            }
        }
        let log = SARIF.Log(runs: [.init(
            tool: .init(driver: .init(
                name: "Skills Atlas", version: Usage.version,
                informationUri: "https://github.com/August-Office/skills-atlas",
                rules: rules.values.sorted { $0.id < $1.id }
            )),
            results: results
        )])
        return json(log)
    }
}

/// The subset of SARIF 2.1.0 that `atlas check` writes. https://docs.oasis-open.org/sarif/sarif/v2.1.0/
enum SARIF {
    static func level(_ severity: Severity) -> String {
        switch severity {
        case .critical: "error"
        case .warning: "warning"
        case .info: "note"
        }
    }

    struct Log: Encodable {
        let version = "2.1.0"
        let schema = "https://json.schemastore.org/sarif-2.1.0.json"
        let runs: [Run]
        enum CodingKeys: String, CodingKey { case version, schema = "$schema", runs }
    }
    struct Run: Encodable { let tool: Tool; let results: [Result] }
    struct Tool: Encodable { let driver: Driver }
    struct Driver: Encodable {
        let name: String
        let version: String
        let informationUri: String
        let rules: [Rule]
    }
    struct Text: Encodable { let text: String }
    struct Rule: Encodable {
        let id: String
        let name: String
        let shortDescription: Text
        let help: Text
        let defaultConfiguration: Configuration
    }
    struct Configuration: Encodable { let level: String }
    struct Result: Encodable {
        let ruleId: String
        let level: String
        let message: Text
        let locations: [Location]
        let partialFingerprints: [String: String]
    }
    struct Location: Encodable { let physicalLocation: PhysicalLocation }
    struct PhysicalLocation: Encodable {
        let artifactLocation: ArtifactLocation
        let region: Region?
    }
    /// `uri` must be a URI reference: segments percent-encoded, `/` kept. A path under the base is
    /// relative to `%SRCROOT%`; one outside it (an absolute path) is a `file://` URI on its own.
    struct ArtifactLocation: Encodable { let uri: String; let uriBaseId: String? }

    /// RFC 3986 `pchar` without `:` (a relative reference's first segment can't contain one) and
    /// without `%`, which is always encoded.
    private static let segmentCharacters: CharacterSet = {
        var set = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        set.insert(charactersIn: "!$&'()*+,;=@")
        return set
    }()

    static func encodedPath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).map {
            String($0).addingPercentEncoding(withAllowedCharacters: segmentCharacters) ?? ""
        }.joined(separator: "/")
    }

    static func location(_ path: String) -> ArtifactLocation {
        if path.hasPrefix("/") {
            return ArtifactLocation(uri: "file://" + encodedPath(path), uriBaseId: nil)
        }
        return ArtifactLocation(uri: encodedPath(path), uriBaseId: "%SRCROOT%")
    }
    struct Region: Encodable { let startLine: Int }
}
