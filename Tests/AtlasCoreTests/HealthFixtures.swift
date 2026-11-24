import Foundation
@testable import AtlasCore

/// Temporary skill packages for health and security tests. Nothing in them is ever executed.
struct HealthFixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "atlas-health-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    /// Creates `name/` with a valid SKILL.md (unless `manifest` overrides it) and extra files.
    @discardableResult
    func skill(_ name: String = "example", manifest: String? = nil, body: String = "# Steps\n\nDo the thing.\n",
               files: [String: String] = [:], executable: Set<String> = []) throws -> URL {
        let folder = root.appending(path: name)
        let text = manifest ?? "---\nname: \(name)\ndescription: Does a thing when asked.\n---\n\(body)"
        try write(text, to: folder.appending(path: "SKILL.md"))
        for (path, contents) in files {
            let url = folder.appending(path: path)
            try write(contents, to: url)
            if executable.contains(path) {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            }
        }
        return folder
    }

    func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func writeData(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func analyze(_ folder: URL, checkFolderName: Bool = true) throws -> [Finding] {
        try PackageAnalysis.analyze(folder: folder, checkFolderName: checkFolderName).findings
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

extension [Finding] {
    func with(_ rule: FindingRule) -> [Finding] { filter { $0.rule == rule } }
    func has(_ rule: FindingRule, _ severity: FindingSeverity? = nil) -> Bool {
        contains { $0.rule == rule && (severity == nil || $0.severity == severity) }
    }
}
