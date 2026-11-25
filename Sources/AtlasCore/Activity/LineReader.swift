import Foundation

/// Streams newline-separated records from a file without loading it whole.
enum LineReader {
    static let chunkSize = 1 << 20
    /// Longer lines are skipped. Claude transcripts can embed images, so lines of a few MiB are normal.
    static let maxLineLength = 16 << 20

    struct Result {
        /// The byte offset at the last processed record boundary, including skipped lines.
        var end: UInt64
        var oversizedLines = 0
    }

    /// Calls `body` with each complete line from `offset`. A final line without a trailing newline is
    /// passed on only when it is complete JSON, so a line still being written is read next time.
    static func read(_ url: URL, from offset: UInt64, body: (Data) -> Void) throws -> Result {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: offset)

        var result = Result(end: offset)
        var buffer = Data()
        var bufferStart = offset
        var discarding = false

        while true {
            let chunk = try handle.read(upToCount: chunkSize) ?? Data()
            if chunk.isEmpty { break }
            // The buffered prefix was searched in earlier chunks.
            var searchStart = buffer.endIndex
            buffer.append(chunk)
            var lineStart = buffer.startIndex
            while let newline = buffer[searchStart...].firstIndex(of: 0x0A) {
                if discarding {
                    discarding = false
                } else if newline - lineStart > maxLineLength {
                    result.oversizedLines += 1
                } else if newline > lineStart {
                    body(Data(buffer[lineStart..<newline]))
                }
                lineStart = newline + 1
                searchStart = lineStart
            }
            let consumed = lineStart - buffer.startIndex
            if consumed > 0 {
                bufferStart += UInt64(consumed)
                result.end = bufferStart
                buffer = Data(buffer[lineStart...])
            }
            if buffer.count > maxLineLength {
                if !discarding { result.oversizedLines += 1 }
                discarding = true
                bufferStart += UInt64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
            }
        }

        if !discarding, !buffer.isEmpty,
           (try? JSONSerialization.jsonObject(with: buffer)) != nil {
            body(buffer)
            result.end = bufferStart + UInt64(buffer.count)
        }
        return result
    }
}

extension Data {
    func contains(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { bytes in range(of: Data(bytes)) != nil }
    }

    func contains(_ text: String) -> Bool { range(of: Data(text.utf8)) != nil }

    var jsonObject: [String: Any]? { (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] }
}

/// Small helpers for reading untyped JSON without failing on unknown shapes.
extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        guard let value = self[key] as? String, !value.isEmpty else { return nil }
        return value
    }

    func object(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func objects(_ key: String) -> [[String: Any]] { self[key] as? [[String: Any]] ?? [] }
}
