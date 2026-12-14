import CryptoKit
import Foundation

/// Git object hashes, computed locally. They let Atlas compare a folder on disk with a GitHub tree
/// or a `skills` CLI `skillFolderHash` without any network access.
enum GitHash {
    static func blob(_ data: Data) -> String {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("blob \(data.count)\0".utf8))
        hasher.update(data: data)
        return hasher.finalize().hex
    }

    /// The git tree SHA a commit of `folder` would have. Atlas's excluded names (`.git`, `.DS_Store`,
    /// `__MACOSX`) are left out, and empty folders are skipped, as git doesn't store them. `replacing`
    /// stands in for the contents of top-level files.
    static func tree(of folder: URL, replacing: [String: Data] = [:]) throws -> String? {
        let manager = FileManager.default
        let names = try manager.contentsOfDirectory(atPath: folder.path)
        var entries: [(name: String, sortKey: [UInt8], mode: String, sha: String)] = []
        for name in names where !PackageScanner.excludedNames.contains(name) {
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let attributes = try manager.attributesOfItem(atPath: url.path)
            switch attributes[.type] as? FileAttributeType {
            case .typeDirectory?:
                guard let sha = try tree(of: url) else { continue }
                entries.append((name, Array((name + "/").utf8), "40000", sha))
            case .typeRegular?:
                let mode = ((attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0) & 0o100 != 0 ? "100755" : "100644"
                entries.append((name, Array(name.utf8), mode, blob(try replacing[name] ?? Data(contentsOf: url))))
            case .typeSymbolicLink?:
                let target = try manager.destinationOfSymbolicLink(atPath: url.path)
                entries.append((name, Array(name.utf8), "120000", blob(Data(target.utf8))))
            default:
                continue
            }
        }
        guard !entries.isEmpty else { return nil }
        entries.sort { $0.sortKey.lexicographicallyPrecedes($1.sortKey) }
        var body = Data()
        for entry in entries {
            body.append(Data("\(entry.mode) \(entry.name)\0".utf8))
            body.append(Data(hexBytes: entry.sha))
        }
        var hasher = Insecure.SHA1()
        hasher.update(data: Data("tree \(body.count)\0".utf8))
        hasher.update(data: body)
        return hasher.finalize().hex
    }
}

extension Data {
    init(hexBytes hex: String) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex, let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) {
            bytes.append(UInt8(hex[index..<next], radix: 16) ?? 0)
            index = next
        }
        self.init(bytes)
    }
}
