import Foundation
@testable import AtlasCore

/// Replaces the network in tests. Every request is recorded; `handler` answers it.
final class StubTransport: HTTPTransport, @unchecked Sendable {
    typealias Reply = (status: Int, headers: [String: String], body: Data)
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: @Sendable (URLRequest) -> Reply

    init(_ handler: @escaping @Sendable (URLRequest) -> Reply) { self.handler = handler }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var apiRequests: [URLRequest] { requests.filter { $0.url?.host == "api.github.com" } }

    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let reply = handler(request)
        guard reply.body.count <= limit else { throw AtlasError("too large") }
        return (reply.body, HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!)
    }
}

/// An in-memory public GitHub repository served through `StubTransport`.
final class FakeGitHub: @unchecked Sendable {
    let owner = "octo", repo = "skills"
    private let lock = NSLock()
    private var files: [String: (data: Data, executable: Bool)] = [:]
    private var symlinks: [String: String] = [:]
    private(set) var revision = 1
    var remaining = 60
    var exhausted = false

    init(_ files: [String: String]) {
        for (path, text) in files { self.files[path] = (Data(text.utf8), false) }
    }

    func set(_ path: String, _ text: String?, executable: Bool = false) {
        lock.withLock {
            files[path] = text.map { (Data($0.utf8), executable) }
            revision += 1
        }
    }

    func link(_ path: String, to target: String) {
        lock.withLock { symlinks[path] = target; revision += 1 }
    }

    var commitSHA: String { String(repeating: String(format: "%x", revision % 16), count: 40) }

    /// Writes the repository to disk so `GitHash` computes the same tree SHAs git would.
    func treeJSON() throws -> Data {
        let (files, symlinks) = lock.withLock { (self.files, self.symlinks) }
        let root = FileManager.default.temporaryDirectory.appending(path: "fake-github-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var entries: [[String: Any]] = []
        var folders = Set<String>()
        for (path, file) in files {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try file.data.write(to: url)
            if file.executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
            entries.append(["path": path, "mode": file.executable ? "100755" : "100644", "type": "blob",
                            "sha": GitHash.blob(file.data), "size": file.data.count])
            var parts = path.split(separator: "/").dropLast()
            while !parts.isEmpty { folders.insert(parts.joined(separator: "/")); parts = parts.dropLast() }
        }
        for (path, target) in symlinks {
            let url = root.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
            entries.append(["path": path, "mode": "120000", "type": "blob", "sha": GitHash.blob(Data(target.utf8)), "size": target.utf8.count])
        }
        for folder in folders {
            entries.append(["path": folder, "mode": "040000", "type": "tree", "sha": try GitHash.tree(of: root.appending(path: folder))!])
        }
        return try JSONSerialization.data(withJSONObject: [
            "sha": try GitHash.tree(of: root)!, "truncated": false,
            "tree": entries.sorted { ($0["path"] as! String) < ($1["path"] as! String) }
        ])
    }

    func reply(_ request: URLRequest) -> StubTransport.Reply {
        let url = request.url!
        let reset = "\(Int(Date().timeIntervalSince1970) + 1800)"
        var headers = ["x-ratelimit-limit": "60", "x-ratelimit-reset": reset]
        if url.host == "raw.githubusercontent.com" {
            let parts = url.path.split(separator: "/").dropFirst(3).joined(separator: "/")
            let file = lock.withLock { files[parts] }
            return file.map { (200, [:], $0.data) } ?? (404, [:], Data())
        }
        let left = lock.withLock { () -> Int in
            if remaining > 0 { remaining -= 1 }
            return remaining
        }
        headers["x-ratelimit-remaining"] = "\(left)"
        if lock.withLock({ exhausted }) { headers["x-ratelimit-remaining"] = "0"; return (403, headers, Data(#"{"message":"API rate limit exceeded"}"#.utf8)) }
        if url.path.contains("/git/trees/") {
            let etag = "\"rev-\(revision)\""
            headers["ETag"] = etag
            if request.value(forHTTPHeaderField: "If-None-Match") == etag { return (304, headers, Data()) }
            return (200, headers, try! treeJSON())
        }
        if url.path.hasSuffix("/commits") {
            let body = try! JSONSerialization.data(withJSONObject: [[
                "sha": commitSHA, "commit": ["committer": ["date": "2026-11-01T10:00:00Z"]]
            ]])
            return (200, headers, body)
        }
        return (404, headers, Data())
    }

    func client(freshness: TimeInterval = 0) -> (GitHubClient, StubTransport) {
        let transport = StubTransport { [self] in reply($0) }
        return (GitHubClient(transport: transport, freshness: freshness), transport)
    }
}

/// Builds ZIP archives by hand, including malformed ones.
enum ZipBuilder {
    struct Item {
        var name: String
        var data: Data = Data()
        var mode: UInt32 = 0o100644
        var deflate = false
        var declaredSize: Int?
        var madeBy: UInt16 = 3
    }

    static func build(_ items: [Item]) -> Data {
        var out = Data(), central = Data()
        func le16(_ value: Int, _ data: inout Data) { data.append(UInt8(value & 0xFF)); data.append(UInt8(value >> 8 & 0xFF)) }
        func le32(_ value: Int, _ data: inout Data) { le16(value & 0xFFFF, &data); le16(value >> 16 & 0xFFFF, &data) }
        for item in items {
            let name = Data(item.name.utf8)
            let payload = item.deflate ? (try! (item.data as NSData).compressed(using: .zlib) as Data) : item.data
            let crc = Int(CRC32.checksum(item.data))
            let size = item.declaredSize ?? item.data.count
            let offset = out.count
            le32(0x0403_4b50, &out); le16(20, &out); le16(0x0800, &out); le16(item.deflate ? 8 : 0, &out)
            le16(0, &out); le16(0, &out); le32(crc, &out); le32(payload.count, &out); le32(size, &out)
            le16(name.count, &out); le16(0, &out); out.append(name); out.append(payload)

            le32(0x0201_4b50, &central); le16(Int(item.madeBy) << 8 | 20, &central); le16(20, &central)
            le16(0x0800, &central); le16(item.deflate ? 8 : 0, &central); le16(0, &central); le16(0, &central)
            le32(crc, &central); le32(payload.count, &central); le32(size, &central); le16(name.count, &central)
            le16(0, &central); le16(0, &central); le16(0, &central); le16(0, &central)
            le32(Int(item.mode) << 16, &central); le32(offset, &central); central.append(name)
        }
        let directoryOffset = out.count
        out.append(central)
        le32(0x0605_4b50, &out); le16(0, &out); le16(0, &out); le16(items.count, &out); le16(items.count, &out)
        le32(central.count, &out); le32(directoryOffset, &out); le16(0, &out)
        return out
    }
}

/// Builds tar and gzip files by hand, including malformed ones.
enum TarBuilder {
    struct Item {
        var name: String
        var data = Data()
        var mode = 0o644
        var type = UInt8(ascii: "0")
        var link = ""
    }

    static func tar(_ items: [Item]) -> Data {
        var out = Data()
        for item in items {
            var header = [UInt8](repeating: 0, count: 512)
            func put(_ text: String, _ at: Int) { for (offset, byte) in text.utf8.enumerated() { header[at + offset] = byte } }
            func octal(_ value: Int, _ at: Int, _ length: Int) { put(String(value, radix: 8).leftPadded(to: length - 1), at) }
            put(item.name, 0)
            octal(item.mode, 100, 8)
            octal(0, 108, 8)
            octal(0, 116, 8)
            octal(item.data.count, 124, 12)
            octal(0, 136, 12)
            header[156] = item.type
            put(item.link, 157)
            put("ustar", 257)
            put("00", 263)
            for index in 148..<156 { header[index] = 32 }
            put(String(header.reduce(0) { $0 + Int($1) }, radix: 8).leftPadded(to: 6), 148)
            header[154] = 0
            out.append(contentsOf: header)
            out.append(item.data)
            out.append(Data(count: (512 - item.data.count % 512) % 512))
        }
        out.append(Data(count: 1024))
        return out
    }

    static func gzip(_ data: Data) -> Data {
        var out = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 3])
        out.append(try! (data as NSData).compressed(using: .zlib) as Data)
        for value in [CRC32.checksum(data), UInt32(truncatingIfNeeded: data.count)] {
            withUnsafeBytes(of: value.littleEndian) { out.append(contentsOf: $0) }
        }
        return out
    }

    static func tarGz(_ items: [Item]) -> Data { gzip(tar(items)) }
}

extension String {
    func leftPadded(to length: Int) -> String { String(repeating: "0", count: max(0, length - count)) + self }
}

func skillText(_ name: String, description: String = "Test instructions", body: String = "# Instructions") -> String {
    "---\nname: \(name)\ndescription: \(description)\n---\n\(body)\n"
}
