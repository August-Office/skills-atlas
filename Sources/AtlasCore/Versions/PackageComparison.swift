import Foundation

/// How one file differs between two package versions.
public struct FileDifference: Identifiable, Hashable, Sendable {
    public enum Status: String, Hashable, Sendable { case added, removed, modified }

    public var id: String { path }
    public let path: String
    public let status: Status
    /// True when either side isn't UTF-8 text, or is too large to diff. Such files get no hunks.
    public let isBinary: Bool
    public let oldSize: Int64?
    public let newSize: Int64?
    /// Set when only the execute bit changed or it changed along with the content.
    public let executableChanged: Bool
    /// Line-level changes for text files. Empty for binary files and for mode-only changes.
    public let hunks: [DiffHunk]
}

/// File-level and line-level differences between two package folders.
public struct PackageDifference: Sendable {
    public let files: [FileDifference]
    public let unchangedCount: Int

    public var isIdentical: Bool { files.isEmpty }
    public var added: [FileDifference] { files.filter { $0.status == .added } }
    public var removed: [FileDifference] { files.filter { $0.status == .removed } }
    public var modified: [FileDifference] { files.filter { $0.status == .modified } }
}

enum PackageComparison {
    /// Files larger than this are compared by content hash only.
    static let maxTextBytes: Int64 = 1_000_000

    static func compare(old: URL, new: URL) throws -> PackageDifference {
        let before = try PackageScanner.inventory(of: old, hashing: false)
        let after = try PackageScanner.inventory(of: new, hashing: false)
        if let limit = before.limitMessage ?? after.limitMessage {
            throw AtlasError("Atlas couldn’t compare every file. " + limit)
        }
        let oldRoot = old.resolvingSymlinksInPath()
        let newRoot = new.resolvingSymlinksInPath()
        let oldFiles = Dictionary(before.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let newFiles = Dictionary(after.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var differences: [FileDifference] = []
        var unchanged = 0

        for path in Set(oldFiles.keys).union(newFiles.keys).sorted() {
            let left = oldFiles[path], right = newFiles[path]
            let leftData = try left.map { try content(of: $0, in: oldRoot) } ?? nil
            let rightData = try right.map { try content(of: $0, in: newRoot) } ?? nil
            switch (left, right) {
            case (let left?, let right?):
                let sameContent: Bool = if left.kind != right.kind {
                    false
                } else if left.kind == .symlink {
                    left.linkTarget == right.linkTarget
                } else if left.size != right.size {
                    false
                } else if let leftData, let rightData {
                    leftData == rightData
                } else {
                    try PackageScanner.contentDigest(oldRoot.appending(path: path))
                        == PackageScanner.contentDigest(newRoot.appending(path: path))
                }
                let modeChanged = left.isExecutable != right.isExecutable
                if sameContent && !modeChanged { unchanged += 1; continue }
                differences.append(difference(path, .modified, left, right, leftData, rightData, sameContent: sameContent,
                                              modeChanged: modeChanged))
            case (let left?, nil):
                differences.append(difference(path, .removed, left, nil, leftData, nil, sameContent: false, modeChanged: false))
            case (nil, let right?):
                differences.append(difference(path, .added, nil, right, nil, rightData, sameContent: false, modeChanged: false))
            case (nil, nil):
                break
            }
        }
        // Nonempty folders are already represented by their children. A new empty
        // folder also changes the package fingerprint and needs its own row.
        func folders(_ inventory: PackageInventory) -> (all: Set<String>, empty: Set<String>) {
            let all = Set(inventory.entries.filter { $0.kind == .directory }.map(\.path))
            let parents = inventory.entries.map { ($0.path as NSString).deletingLastPathComponent }
            return (all, all.subtracting(parents))
        }
        let left = folders(before), right = folders(after)
        for (paths, status) in [(left.empty.subtracting(right.all), FileDifference.Status.removed),
                                (right.empty.subtracting(left.all), .added)] {
            for path in paths.sorted() {
                differences.append(FileDifference(path: path + "/", status: status, isBinary: false,
                                                  oldSize: nil, newSize: nil, executableChanged: false, hunks: []))
            }
        }
        return PackageDifference(files: differences, unchangedCount: unchanged)
    }

    /// Bytes for small regular files; nil for large files and links.
    private static func content(of entry: PackageEntry, in root: URL) throws -> Data? {
        if entry.kind == .symlink { return Data((entry.linkTarget ?? "").utf8) }
        guard entry.kind == .file, entry.size <= maxTextBytes else { return nil }
        return try Data(contentsOf: root.appending(path: entry.path, directoryHint: .notDirectory))
    }

    private static func text(_ data: Data?) -> String? {
        guard let data, !data.contains(0) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func difference(
        _ path: String, _ status: FileDifference.Status, _ left: PackageEntry?, _ right: PackageEntry?,
        _ leftData: Data?, _ rightData: Data?, sameContent: Bool, modeChanged: Bool
    ) -> FileDifference {
        let leftText = left == nil ? "" : text(leftData)
        let rightText = right == nil ? "" : text(rightData)
        let isBinary = leftText == nil || rightText == nil
        let hunks = !isBinary && !sameContent ? TextDiff.hunks(old: leftText!, new: rightText!) : []
        return FileDifference(path: path, status: status, isBinary: isBinary, oldSize: left?.size, newSize: right?.size,
                              executableChanged: modeChanged, hunks: hunks)
    }
}

extension Library {
    /// Compares any two package folders: two local copies, a copy and a backup, or a copy and a
    /// staged remote version. `old` is the baseline.
    public func compare(_ old: URL, _ new: URL) throws -> PackageDifference {
        try PackageComparison.compare(old: old, new: new)
    }

    /// What changes if `location` is rolled back to `version`.
    public func compare(_ location: SkillLocation, with version: BackupVersion) throws -> PackageDifference {
        try PackageComparison.compare(old: location.folder, new: version.packageFolder)
    }
}
