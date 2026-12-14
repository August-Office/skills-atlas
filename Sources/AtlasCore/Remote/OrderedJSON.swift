import Foundation

/// A JSON document that keeps member order and the exact text of every value.
///
/// `JSONSerialization` returns dictionaries, which lose key order, and its pretty printer writes
/// `"key" : value`. The `skills` CLI writes `JSON.stringify(lock, null, 2)`, so a file round-tripped
/// through a dictionary would differ from the CLI's in every line. This type parses the file, lets
/// Atlas change a few members, and writes it back in the CLI's format. Values nobody touched keep
/// their original text, so unknown fields survive unchanged.
enum OrderedJSON: Equatable {
    struct Member: Equatable {
        var key: String
        var rawKey: String
        var value: OrderedJSON
    }

    case object([Member])
    case array([OrderedJSON])
    /// A string, number, `true`, `false` or `null`, as written in the file (strings keep their quotes).
    case scalar(String)

    struct ParseError: Error {}

    // MARK: Parsing

    /// Parses `data`, or throws when it isn't one JSON value with unique object keys.
    static func parse(_ data: Data) throws -> OrderedJSON {
        // Foundation does the strict validation; the parser below only has to keep the order.
        _ = try JSONSerialization.jsonObject(with: data, options: [])
        var parser = Parser(bytes: Array(data))
        let value = try parser.value(depth: 0)
        parser.skipSpace()
        guard parser.atEnd else { throw ParseError() }
        return value
    }

    private struct Parser {
        let bytes: [UInt8]
        var index = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        var atEnd: Bool { index >= bytes.count }

        mutating func skipSpace() {
            while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
        }

        mutating func value(depth: Int) throws -> OrderedJSON {
            guard depth < 64 else { throw ParseError() }
            skipSpace()
            guard index < bytes.count else { throw ParseError() }
            switch bytes[index] {
            case UInt8(ascii: "{"):
                index += 1
                var members: [Member] = []
                var seen = Set<String>()
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object([]) }
                while true {
                    skipSpace()
                    let raw = try string()
                    let key = try Self.decode(raw)
                    guard seen.insert(key).inserted else { throw ParseError() }
                    skipSpace()
                    guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else { throw ParseError() }
                    index += 1
                    members.append(Member(key: key, rawKey: raw, value: try value(depth: depth + 1)))
                    skipSpace()
                    guard index < bytes.count else { throw ParseError() }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    guard bytes[index] == UInt8(ascii: "}") else { throw ParseError() }
                    index += 1
                    return .object(members)
                }
            case UInt8(ascii: "["):
                index += 1
                var items: [OrderedJSON] = []
                skipSpace()
                if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array([]) }
                while true {
                    items.append(try value(depth: depth + 1))
                    skipSpace()
                    guard index < bytes.count else { throw ParseError() }
                    if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                    guard bytes[index] == UInt8(ascii: "]") else { throw ParseError() }
                    index += 1
                    return .array(items)
                }
            case UInt8(ascii: "\""):
                return .scalar(try string())
            default:
                let start = index
                while index < bytes.count, !([0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x5D, 0x7D].contains(bytes[index])) { index += 1 }
                guard index > start else { throw ParseError() }
                return .scalar(String(decoding: bytes[start..<index], as: UTF8.self))
            }
        }

        /// The raw text of a string token, quotes included.
        mutating func string() throws -> String {
            guard index < bytes.count, bytes[index] == UInt8(ascii: "\"") else { throw ParseError() }
            let start = index
            index += 1
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\\"): index += 2
                case UInt8(ascii: "\""):
                    index += 1
                    return String(decoding: bytes[start..<index], as: UTF8.self)
                default: index += 1
                }
            }
            throw ParseError()
        }

        static func decode(_ raw: String) throws -> String {
            guard let text = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String
            else { throw ParseError() }
            return text
        }
    }

    // MARK: Writing

    /// The text `JSON.stringify(value, null, 2)` produces.
    func serialized() -> String {
        var output = ""
        write(to: &output, indent: "")
        return output
    }

    private func write(to output: inout String, indent: String) {
        switch self {
        case .scalar(let raw):
            output += raw
        case .array(let items):
            guard !items.isEmpty else { output += "[]"; return }
            let inner = indent + "  "
            output += "[\n"
            for (offset, item) in items.enumerated() {
                output += inner
                item.write(to: &output, indent: inner)
                output += offset == items.count - 1 ? "\n" : ",\n"
            }
            output += indent + "]"
        case .object(let members):
            guard !members.isEmpty else { output += "{}"; return }
            let inner = indent + "  "
            output += "{\n"
            for (offset, member) in members.enumerated() {
                output += inner + member.rawKey + ": "
                member.value.write(to: &output, indent: inner)
                output += offset == members.count - 1 ? "\n" : ",\n"
            }
            output += indent + "}"
        }
    }

    /// A JSON string token for `text`, escaped the way `JSON.stringify` does it.
    static func stringToken(_ text: String) -> String {
        var token = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": token += "\\\""
            case "\\": token += "\\\\"
            case "\n": token += "\\n"
            case "\r": token += "\\r"
            case "\t": token += "\\t"
            case "\u{08}": token += "\\b"
            case "\u{0C}": token += "\\f"
            case _ where scalar.value < 0x20: token += String(format: "\\u%04x", scalar.value)
            default: token.unicodeScalars.append(scalar)
            }
        }
        return token + "\""
    }

    // MARK: Sorting

    /// The document as the CLI's `stringifyLock` writes it (skills 1.10.0): object keys sorted at every
    /// level and strings written the way `JSON.stringify` does. Array order is kept. Keys sort by UTF-16
    /// code unit, except that an integer-like key (`"7"`) comes first and in numeric order, because
    /// JavaScript objects enumerate those first.
    func sortedForLock() -> OrderedJSON {
        switch self {
        case .scalar(let raw):
            if raw.hasPrefix("\""), let text = try? Parser.decode(raw) { return .scalar(Self.stringToken(text)) }
            return self
        case .array(let items):
            return .array(items.map { $0.sortedForLock() })
        case .object(let members):
            let sorted = members.map { Member(key: $0.key, rawKey: Self.stringToken($0.key), value: $0.value.sortedForLock()) }
                .sorted { Self.keyPrecedes($0.key, $1.key) }
            return .object(sorted)
        }
    }

    private static func arrayIndex(_ key: String) -> UInt32? {
        guard key == "0" || key.wholeMatch(of: /[1-9][0-9]{0,9}/) != nil, let value = UInt32(key), value < UInt32.max else { return nil }
        return value
    }

    private static func keyPrecedes(_ left: String, _ right: String) -> Bool {
        switch (arrayIndex(left), arrayIndex(right)) {
        case let (a?, b?): return a < b
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return Array(left.utf16).lexicographicallyPrecedes(Array(right.utf16))
        }
    }

    // MARK: Reading and editing

    var members: [Member]? {
        if case .object(let members) = self { members } else { nil }
    }

    subscript(key: String) -> OrderedJSON? {
        members?.first { $0.key == key }?.value
    }

    /// The decoded text of a string member, or nil when it is missing or not a string.
    func string(_ key: String) -> String? {
        guard case .scalar(let raw)? = self[key], raw.hasPrefix("\"") else { return nil }
        return try? Parser.decode(raw)
    }

    /// The integer in a number member.
    func integer(_ key: String) -> Int? {
        guard case .scalar(let raw)? = self[key] else { return nil }
        return Int(raw)
    }

    /// Changes the object at `path` the way assigning or deleting a property does in JavaScript: an
    /// existing member keeps its place, a new one goes last, and nil removes it.
    mutating func setMember(_ key: String, to token: String?, at path: [String]) {
        guard case .object(var members) = self else { return }
        if let first = path.first {
            guard let index = members.firstIndex(where: { $0.key == first }) else { return }
            members[index].value.setMember(key, to: token, at: Array(path.dropFirst()))
        } else if let index = members.firstIndex(where: { $0.key == key }) {
            if let token { members[index].value = .scalar(token) } else { members.remove(at: index) }
        } else if let token {
            members.append(Member(key: key, rawKey: Self.stringToken(key), value: .scalar(token)))
        }
        self = .object(members)
    }
}
