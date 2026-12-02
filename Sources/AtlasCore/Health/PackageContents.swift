import Foundation

/// Bounded, read-only access to the text in a package. Nothing here executes or interprets a file:
/// it reads bytes, decides whether they are text, and splits them into lines.
struct PackageContents: Sendable {
    enum FileClass: Sendable, Equatable {
        case text
        case machineCode(String)
        case binary
        case tooLarge
        case unreadable
    }

    struct TextFile: Sendable {
        let path: String
        let text: String
        // Worked out once: every check reads them.
        let lines: [Substring]
        let isMarkdown: Bool
        let isScript: Bool

        init(path: String, text: String, isExecutable: Bool) {
            self.path = path
            self.text = text
            lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let name = path.split(separator: "/").last ?? ""
            let dot = name.lastIndex(of: ".")
            let fileExtension = dot.map { $0 == name.startIndex ? "" : name[name.index(after: $0)...].lowercased() } ?? ""
            isMarkdown = path == "SKILL.md" || ["md", "mdx", "markdown", "txt", "rst", "prompt"].contains(fileExtension)
            isScript = !isMarkdown && (PackageContents.scriptExtensions.contains(fileExtension) || text.hasPrefix("#!")
                || isExecutable || (path.hasPrefix("scripts/") && fileExtension.isEmpty))
        }
    }

    static let maxFileBytes = 1 << 20
    static let maxTotalBytes = 24 << 20
    static let scriptExtensions: Set<String> = [
        "sh", "bash", "zsh", "fish", "ksh", "command", "tool", "py", "rb", "pl", "pm", "php", "js", "mjs", "cjs", "ts",
        "mts", "cts", "ps1", "psm1", "bat", "cmd", "applescript", "scpt", "lua", "r", "jl", "swift", "go",
    ]

    let files: [TextFile]
    let classes: [String: FileClass]
    /// Text files Atlas didn't read because a file or the whole package was over the read budget.
    let skippedForSize: [String]

    /// Reads every regular file in `inventory`, up to the per-file and total byte budgets.
    static func read(root: URL, inventory: PackageInventory) -> PackageContents {
        var files: [TextFile] = []
        var classes: [String: FileClass] = [:]
        var skipped: [String] = []
        var budget = maxTotalBytes
        // Read SKILL.md and small files first so a large asset can't starve the instructions.
        let candidates = inventory.entries.filter { $0.kind == .file }.sorted {
            ($0.path == "SKILL.md" ? -1 : $0.size) < ($1.path == "SKILL.md" ? -1 : $1.size)
        }
        for entry in candidates {
            guard let (handle, size) = try? PackageFileReader.openRegularFile(root: root, path: entry.path) else {
                classes[entry.path] = .unreadable
                continue
            }
            defer { try? handle.close() }
            let head = (try? handle.read(upToCount: 4096)) ?? Data()
            if let format = machineCodeFormat(head) {
                classes[entry.path] = .machineCode(format)
                continue
            }
            if head.contains(0) {
                classes[entry.path] = .binary
                continue
            }
            if size > maxFileBytes || size > budget {
                classes[entry.path] = .tooLarge
                skipped.append(entry.path)
                continue
            }
            let remaining = min(maxFileBytes, budget) - head.count
            guard remaining >= 0 else {
                classes[entry.path] = .tooLarge
                skipped.append(entry.path)
                continue
            }
            let rest = (try? handle.read(upToCount: remaining + 1)) ?? Data()
            guard rest.count <= remaining else {
                classes[entry.path] = .tooLarge
                skipped.append(entry.path)
                continue
            }
            let data = head + rest
            budget -= data.count
            guard let text = decode(data) else {
                classes[entry.path] = .binary
                continue
            }
            classes[entry.path] = .text
            files.append(TextFile(path: entry.path, text: text, isExecutable: entry.isExecutable))
        }
        files.sort { $0.path < $1.path }
        return PackageContents(files: files, classes: classes, skippedForSize: skipped.sorted())
    }

    /// Strict UTF-8 first; tolerate a few invalid bytes, but treat mostly-invalid data as binary.
    static func decode(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return normalizeNewlines(text) }
        let lossy = String(decoding: data, as: UTF8.self)
        let replacements = lossy.unicodeScalars.lazy.filter { $0 == "\u{FFFD}" }.count
        return replacements * 100 > max(lossy.unicodeScalars.count, 1) ? nil : normalizeNewlines(lossy)
    }

    static func normalizeNewlines(_ text: String) -> String {
        text.unicodeScalars.contains("\r") ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : text
    }

    /// Recognises compiled machine code by its magic number.
    static func machineCodeFormat(_ head: Data) -> String? {
        let bytes = [UInt8](head.prefix(4))
        guard bytes.count >= 4 else {
            return nil
        }
        switch (bytes[0], bytes[1], bytes[2], bytes[3]) {
        case (0xFE, 0xED, 0xFA, 0xCE), (0xFE, 0xED, 0xFA, 0xCF), (0xCE, 0xFA, 0xED, 0xFE), (0xCF, 0xFA, 0xED, 0xFE):
            return "Mach-O executable"
        case (0xCA, 0xFE, 0xBA, 0xBE), (0xBE, 0xBA, 0xFE, 0xCA):
            // Java shares the big-endian magic, but puts its class version where Mach-O has a slice count.
            guard head.count >= 8 else { return nil }
            let count = Array(head.prefix(8).dropFirst(4))
            let slices = (bytes[0] == 0xCA ? count : count.reversed()).reduce(0) { ($0 << 8) | Int($1) }
            return (1...32).contains(slices) ? "Mach-O universal binary" : nil
        case (0xCA, 0xFE, 0xBA, 0xBF), (0xBF, 0xBA, 0xFE, 0xCA):
            return "Mach-O universal binary"
        case (0x7F, 0x45, 0x4C, 0x46):
            return "ELF executable"
        case (0x00, 0x61, 0x73, 0x6D):
            return "WebAssembly module"
        case (0x4D, 0x5A, _, _) where head.contains(0):
            return "Windows executable"
        default:
            return nil
        }
    }
}

/// Splits Markdown lines into code and prose, so documentation that mentions a command is treated
/// differently from a script that runs it.
struct MarkdownLines {
    struct Line {
        let number: Int
        let text: Substring
        let inFence: Bool
        /// Inline code spans, or the whole line inside a fence.
        let code: [Substring]
        /// Everything outside code.
        let prose: String
    }

    let lines: [Line]

    init(_ lines: [Substring], firstLine: Int = 1) {
        var result: [Line] = []
        var fence: Substring?
        for (offset, line) in lines.enumerated() {
            let number = firstLine + offset
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            if let marker = Self.fenceMarker(trimmed) {
                if fence == nil { fence = marker } else if trimmed.hasPrefix(fence!) { fence = nil }
                result.append(Line(number: number, text: line, inFence: true, code: [], prose: ""))
                continue
            }
            if fence != nil {
                result.append(Line(number: number, text: line, inFence: true, code: [line], prose: ""))
                continue
            }
            let parts = line.split(separator: "`", omittingEmptySubsequences: false)
            var code: [Substring] = []
            var prose = ""
            for (index, part) in parts.enumerated() {
                if index % 2 == 1 && index < parts.count - 1 { code.append(part) } else { prose += part + " " }
            }
            result.append(Line(number: number, text: line, inFence: false, code: code, prose: prose))
        }
        self.lines = result
    }

    private static func fenceMarker(_ line: Substring) -> Substring? {
        if line.hasPrefix("```") { return line.prefix { $0 == "`" } }
        if line.hasPrefix("~~~") { return line.prefix { $0 == "~" } }
        return nil
    }
}

extension NSRegularExpression {
    convenience init(pattern: String, caseInsensitive: Bool) {
        // Patterns are compile-time constants; a bad one is a programmer error.
        try! self.init(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : [])
    }

    func firstMatch(in text: some StringProtocol) -> String? {
        let string = String(text)
        let range = NSRange(string.startIndex..., in: string)
        guard let match = firstMatch(in: string, range: range), let found = Range(match.range, in: string) else { return nil }
        return String(string[found])
    }

    func matches(_ text: some StringProtocol) -> Bool {
        let string = String(text)
        return firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil
    }

    func allMatches(in text: String, group: Int = 0) -> [(String, Range<String.Index>)] {
        matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range(at: group), in: text) else { return nil }
            return (String(text[range]), range)
        }
    }
}
