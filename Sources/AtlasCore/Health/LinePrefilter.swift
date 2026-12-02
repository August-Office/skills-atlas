import Darwin

/// A cheap check that a line could match a pattern at all, before running a regular expression on it.
///
/// Each pattern lists words it can't match without. A line missing them is skipped. It may only skip
/// lines that can't match, so it's conservative: letters compare without case, and a line with a
/// character that folds to ASCII letters (such as "ſ" to "s") is never skipped.
struct LinePrefilter {
    /// Every group needs at least one of its words. No groups means the pattern always runs.
    struct Words: Sendable {
        struct Word: Sendable {
            let bytes: [UInt8]
            let mask: Mask
        }

        let groups: [[Word]]

        init(_ groups: [String]...) {
            self.groups = groups.map { $0.map { text in
                let bytes = Array(text.utf8)
                var mask = Mask()
                for byte in bytes { mask.insert(byte) }
                return Word(bytes: bytes, mask: mask)
            } }
        }
    }

    /// Which ASCII characters a text has. A word whose characters aren't all there can't be in it,
    /// and comparing two masks is far cheaper than searching.
    struct Mask: Sendable {
        private var low: UInt64 = 0, high: UInt64 = 0
        mutating func insert(_ byte: UInt8) {
            if byte < 64 { low |= 1 << UInt64(byte) } else if byte < 128 { high |= 1 << UInt64(byte - 64) }
        }
        func contains(_ other: Mask) -> Bool { other.low & ~low == 0 && other.high & ~high == 0 }
    }

    /// The text in lower case, or nil when every pattern has to run on it.
    private let bytes: [UInt8]?
    private let mask: Mask

    init(_ text: some StringProtocol, enabled: Bool = true) {
        var mask = Mask()
        guard enabled else { bytes = nil; self.mask = mask; return }
        var lowered = [UInt8](text.utf8)
        var ascii = true
        for index in lowered.indices {
            let byte = lowered[index]
            if byte >= 0x80 { ascii = false; continue }
            if byte >= 0x41, byte <= 0x5A { lowered[index] = byte | 0x20 }
            mask.insert(lowered[index])
        }
        self.mask = mask
        bytes = ascii || !text.unicodeScalars.contains(where: Self.foldsToASCII) ? lowered : nil
    }

    func mayMatch(_ words: Words) -> Bool {
        guard let bytes else { return true }
        return bytes.withUnsafeBytes { line in
            words.groups.allSatisfy { group in
                group.contains { word in
                    mask.contains(word.mask) && word.bytes.count <= line.count
                        && word.bytes.withUnsafeBytes { memmem(line.baseAddress!, line.count, $0.baseAddress!, $0.count) != nil }
                }
            }
        }
    }

    /// Characters whose case folding holds an ASCII letter: long s, the Kelvin sign, sharp s, ligatures
    /// and a few letters with marks. A test checks this against the regular expression engine.
    static func foldsToASCII(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xDF, 0x130, 0x149, 0x17F, 0x1F0, 0x1E96...0x1E9E, 0x212A, 0xFB00...0xFB06: true
        default: false
        }
    }
}
