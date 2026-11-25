import AppKit
import AtlasCore
import Highlightr
import SwiftUI

/// Picks the highlight.js language for a file, or nil to show it as plain text.
enum CodeLanguage {
    /// Markdown and plain text are left alone: SKILL.md and references read better uncoloured.
    private static let byExtension: [String: String] = [
        "sh": "bash", "bash": "bash", "zsh": "bash", "command": "bash",
        "py": "python", "pyw": "python",
        "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascript",
        "ts": "typescript", "mts": "typescript", "cts": "typescript", "tsx": "typescript",
        "json": "json", "jsonc": "json", "yaml": "yaml", "yml": "yaml", "toml": "ini", "ini": "ini", "cfg": "ini",
        "rb": "ruby", "go": "go", "rs": "rust", "swift": "swift", "java": "java", "kt": "kotlin", "kts": "kotlin",
        "c": "c", "h": "c", "cc": "cpp", "cpp": "cpp", "hpp": "cpp", "m": "objectivec", "cs": "csharp",
        "php": "php", "pl": "perl", "lua": "lua", "sql": "sql", "r": "r", "ps1": "powershell",
        "html": "xml", "htm": "xml", "xml": "xml", "svg": "xml", "plist": "xml",
        "css": "css", "scss": "scss", "less": "less", "diff": "diff", "patch": "diff",
    ]

    private static let byName: [String: String] = [
        "dockerfile": "dockerfile", "makefile": "makefile", "gemfile": "ruby", "rakefile": "ruby",
    ]

    /// Interpreters named on a `#!` line, for scripts without an extension.
    private static let byInterpreter: [String: String] = [
        "sh": "bash", "bash": "bash", "zsh": "bash", "dash": "bash", "ksh": "bash",
        "python": "python", "python3": "python", "node": "javascript", "deno": "typescript", "bun": "typescript",
        "ruby": "ruby", "perl": "perl", "php": "php", "lua": "lua", "pwsh": "powershell",
    ]

    static func detect(path: String, firstLine: Substring? = nil) -> String? {
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension.lowercased()
        if !ext.isEmpty, let language = byExtension[ext] { return language }
        if let language = byName[name.lowercased()] { return language }
        guard let firstLine, firstLine.hasPrefix("#!") else { return nil }
        // `#!/usr/bin/env -S python3 -u` and `#!/bin/bash` both name the interpreter in the first word after any env.
        let words = firstLine.dropFirst(2).split(separator: " ").map { ($0 as Substring).split(separator: "/").last.map(String.init) ?? "" }
        let interpreter = words.first == "env" ? words.dropFirst().first { !$0.hasPrefix("-") } : words.first
        guard let interpreter else { return nil }
        // python3.12 → python3 → python
        let base = interpreter.replacingOccurrences(of: #"[0-9.]+$"#, with: "", options: .regularExpression)
        return byInterpreter[interpreter] ?? byInterpreter[base]
    }

    /// Text above this many UTF-8 bytes is shown plain: highlight.js is quick, but not on megabytes.
    static let maxHighlightBytes = 200_000
}

/// Colours code with highlight.js, off the main thread.
///
/// Highlightr wraps a JavaScriptCore context, which must not be used from two threads at once. This
/// actor owns the only instances and runs on its own serial queue, so long files never hold up the
/// main thread or a cooperative pool thread. Results are cached by text, language and appearance.
actor CodeHighlighter {
    static let shared = CodeHighlighter()

    private let queue = DispatchSerialQueue(label: "SkillsAtlas.CodeHighlighter", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private struct Engine {
        let highlightr: Highlightr
        let languages: Set<String>
        /// The theme's plain-text colour. Runs in it get no colour, so they take the view's ink.
        let base: NSColor?
    }

    private struct Key: Hashable {
        let text: String
        let language: String
        let dark: Bool
        let perLine: Bool
    }

    private var engines: [Bool: Engine] = [:]
    private var failed = false
    private var cache: [Key: (lines: [AttributedString], bytes: Int)] = [:]
    private var order: [Key] = []
    private var cachedBytes = 0
    /// Bytes are an estimate of what the key and the coloured lines hold, not just the source text.
    private static let cacheLimit = (entries: 64, bytes: 24_000_000)

    /// The text coloured and split into lines, or nil when it should stay plain.
    ///
    /// Jobs queue on one serial queue, so a request whose task was cancelled while it waited (the
    /// person moved to another file) is dropped before it starts, and never cached.
    func highlight(_ text: String, language: String?, dark: Bool) -> [AttributedString]? {
        guard let language, text.utf8.count <= CodeLanguage.maxHighlightBytes else { return nil }
        let key = Key(text: text, language: language, dark: dark, perLine: false)
        if let hit = cache[key] { return hit.lines }
        guard !Task.isCancelled, let engine = engine(dark: dark), engine.languages.contains(language),
              let lines = colour(text, language: language, engine: engine, dark: dark),
              !Task.isCancelled else { return nil }
        remember(lines, for: key)
        return lines
    }

    /// Each line coloured on its own, for diffs whose lines come from different versions.
    func highlight(lines: [String], language: String?, dark: Bool) -> [AttributedString]? {
        let joined = lines.joined(separator: "\n")
        guard let language, joined.utf8.count <= CodeLanguage.maxHighlightBytes else { return nil }
        let key = Key(text: joined, language: language, dark: dark, perLine: true)
        if let hit = cache[key] { return hit.lines }
        guard !Task.isCancelled, let engine = engine(dark: dark), engine.languages.contains(language) else { return nil }
        var result: [AttributedString] = []
        result.reserveCapacity(lines.count)
        for line in lines {
            if Task.isCancelled { return nil }
            result.append(colour(line, language: language, engine: engine, dark: dark)?.first ?? AttributedString(line))
        }
        remember(result, for: key)
        return result
    }

    private func engine(dark: Bool) -> Engine? {
        if let engine = engines[dark] { return engine }
        guard !failed else { return nil }
        // The vendored Highlightr reads its script and themes from the app's own resources.
        if Highlightr.resourcesFolder == nil {
            Highlightr.resourcesFolder = devResources.url(forResource: "Highlightr", withExtension: nil)
        }
        guard let highlightr = Highlightr() else { failed = true; return nil }
        // Calm themes with foreground colours only; Atlas keeps its own surfaces and code font.
        guard highlightr.setTheme(to: dark ? "stackoverflow-dark" : "stackoverflow-light") else { failed = true; return nil }
        highlightr.ignoreIllegals = true
        let base = highlightr.highlight("x", as: "plaintext")?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let engine = Engine(highlightr: highlightr, languages: Set(highlightr.supportedLanguages()), base: base)
        engines[dark] = engine
        return engine
    }

    private func colour(_ text: String, language: String, engine: Engine, dark: Bool) -> [AttributedString]? {
        // The fast renderer turns highlight.js spans into attributes itself; the file is never parsed as HTML.
        guard let coloured = engine.highlightr.highlight(text, as: language, fastRender: true),
              // If anything was lost or decoded differently, show the file exactly as it is instead.
              coloured.string == text else { return nil }
        var lines: [AttributedString] = [AttributedString()]
        let whole = coloured.string as NSString
        coloured.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: coloured.length)) { value, range, _ in
            let colour = (value as? NSColor).flatMap { Self.same($0, engine.base) ? nil : Self.calm($0, dark: dark) }
            let pieces = whole.substring(with: range).split(separator: "\n", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if index > 0 { lines.append(AttributedString()) }
                guard !piece.isEmpty else { continue }
                var run = AttributedString(String(piece))
                if let colour { run.foregroundColor = colour }
                lines[lines.count - 1].append(run)
            }
        }
        return lines
    }

    private func remember(_ lines: [AttributedString], for key: Key) {
        let bytes = Self.estimatedSize(lines, key: key)
        cache[key] = (lines, bytes)
        order.append(key)
        cachedBytes += bytes
        while order.count > Self.cacheLimit.entries || cachedBytes > Self.cacheLimit.bytes, order.count > 1 {
            let oldest = order.removeFirst()
            cachedBytes -= cache.removeValue(forKey: oldest)?.bytes ?? 0
        }
    }

    /// A rough size for one cache entry: the key's text, the lines' own copy of it, and per-run and
    /// per-line overhead (each run carries an attribute container with a colour; each line is its own
    /// storage). Deliberately on the high side.
    private static func estimatedSize(_ lines: [AttributedString], key: Key) -> Int {
        let text = key.text.utf8.count
        let runs = lines.reduce(0) { $0 + $1.runs.count }
        return text * 2 + runs * 160 + lines.count * 96
    }

    private static func same(_ a: NSColor, _ b: NSColor?) -> Bool {
        guard let b, let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) < 0.01
    }

    /// Pulls a theme colour a little toward the app's ink, so code sits with the monochrome interface.
    private static func calm(_ colour: NSColor, dark: Bool) -> Color {
        guard let rgb = colour.usingColorSpace(.sRGB) else { return Color(nsColor: colour) }
        let ink: CGFloat = dark ? 237 / 255 : 23 / 255
        let mix: CGFloat = 0.2
        return Color(.sRGB, red: rgb.redComponent * (1 - mix) + ink * mix,
                     green: rgb.greenComponent * (1 - mix) + ink * mix,
                     blue: rgb.blueComponent * (1 - mix) + ink * mix)
    }
}

/// A file's text with line numbers, coloured once the highlighter has it. Plain text shows first.
struct CodeTextView: View {
    let path: String
    let text: String
    @Environment(\.colorScheme) private var colorScheme
    @State private var coloured: [AttributedString]?

    private var lines: [Substring] { text.split(separator: "\n", omittingEmptySubsequences: false) }

    var body: some View {
        let lines = lines
        let language = CodeLanguage.detect(path: path, firstLine: lines.first)
        let digits = String(lines.count).count
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.m) {
                    Text(index + 1, format: .number.grouping(.never))
                        .font(AtlasFont.metadata)
                        .monospacedDigit()
                        .foregroundStyle(AtlasColor.muted)
                        .frame(width: CGFloat(digits) * 8 + 4, alignment: .trailing)
                        .accessibilityHidden(true)
                    line(index, lines)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, AtlasSpace.m)
                .padding(.vertical, 1)
            }
        }
        .font(AtlasFont.code)
        .foregroundStyle(AtlasColor.ink)
        .textSelection(.enabled)
        .padding(.vertical, AtlasSpace.s)
        .task(id: "\(colorScheme == .dark)\(text.hashValue)") {
            coloured = nil
            let result = await CodeHighlighter.shared.highlight(text, language: language, dark: colorScheme == .dark)
            guard !Task.isCancelled else { return }
            coloured = result
        }
    }

    private func line(_ index: Int, _ lines: [Substring]) -> Text {
        if let coloured, coloured.count == lines.count {
            return Text(coloured[index].characters.isEmpty ? AttributedString(" ") : HiddenCharacters.reveal(coloured[index]))
        }
        return HiddenCharacters.text(lines[index])
    }
}

/// Characters that change how code reads without showing up: bidirectional overrides and isolates
/// ("Trojan Source"), zero-width characters, invisible separators and Unicode tag characters (used to
/// hide text from a reader but not from a model). Previews and diffs draw each one as a visible
/// marker such as ⟨U+202E⟩, in a warning colour. Display only: the file itself is never changed.
enum HiddenCharacters {
    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00AD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180B...0x180F,
             0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0x3164, 0xFEFF, 0xFFA0, 0xFFF9...0xFFFB,
             0x1D173...0x1D17A, 0xE0000...0xE007F:
            true
        default:
            false
        }
    }

    static func contains<S: StringProtocol>(_ text: S) -> Bool { text.unicodeScalars.contains(where: isHidden) }

    static func marker(_ scalar: Unicode.Scalar) -> String { "⟨U+\(String(format: "%04X", scalar.value))⟩" }

    /// A plain line, with any hidden characters drawn as markers.
    static func text(_ line: Substring) -> Text {
        if line.isEmpty { return Text(verbatim: " ") }
        guard contains(line) else { return Text(verbatim: String(line)) }
        return Text(reveal(AttributedString(String(line))))
    }

    /// A line with each hidden character replaced by a marker. Other characters keep their runs'
    /// attributes, so colouring still lines up; nothing changes when there's nothing to show.
    static func reveal(_ line: AttributedString) -> AttributedString {
        guard line.unicodeScalars.contains(where: isHidden) else { return line }
        var result = AttributedString()
        for run in line.runs {
            let piece = String(line[run.range].characters)
            var plain = ""
            func flush() {
                guard !plain.isEmpty else { return }
                result.append(AttributedString(plain, attributes: run.attributes))
                plain = ""
            }
            for scalar in piece.unicodeScalars {
                if isHidden(scalar) {
                    flush()
                    var mark = AttributedString(marker(scalar))
                    mark.foregroundColor = .orange
                    mark.backgroundColor = Color.orange.opacity(0.16)
                    result.append(mark)
                } else {
                    plain.unicodeScalars.append(scalar)
                }
            }
            flush()
        }
        return result
    }
}

/// Reads one file for the Files tab: regular files only, never through a link inside the skill folder,
/// at most `limit` bytes.
enum FilePreviewReader {
    enum Preview: Sendable {
        case text(String, truncated: Bool)
        case binary
        case unreadable(String)
    }

    static let limit = 512 * 1024

    /// `path` is relative to `root`, the skill folder the file list was scanned from.
    static func read(root: URL, path: String) async -> Preview {
        await Task.detached(priority: .userInitiated) { readNow(root: root, path: path) }.value
    }

    static func readNow(root: URL, path: String) -> Preview {
        // The skill folder itself may be reached through links (a linked install, /var → /private/var),
        // so it's opened first, as scanned. Inside it, O_NOFOLLOW_ANY refuses a link at any step: a
        // subfolder swapped for a link after the scan (to ~/.ssh, say) can't redirect the read, any
        // more than the file itself can. O_NONBLOCK keeps a swapped-in FIFO from hanging it.
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else {
            return .unreadable("Atlas couldn’t open this file.")
        }
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard folder >= 0 else { return .unreadable("Atlas couldn’t open this file.") }
        defer { close(folder) }
        let descriptor = openat(folder, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return .unreadable("Atlas couldn’t open this file.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            return .unreadable("This isn’t a regular file.")
        }
        guard let data = try? handle.read(upToCount: limit + 1) else { return .text("", truncated: false) }
        let truncated = data.count > limit
        var slice = data.prefix(limit)
        if slice.contains(0) { return .binary }
        // Cut at a character boundary when truncated mid-way through a UTF-8 sequence.
        if truncated { while let last = slice.last, last & 0xC0 == 0x80 { slice = slice.dropLast() }; if let last = slice.last, last >= 0xC0 { slice = slice.dropLast() } }
        guard let text = String(data: slice, encoding: .utf8) else { return .binary }
        return .text(text.replacingOccurrences(of: "\r\n", with: "\n"), truncated: truncated)
    }
}

/// A file's contents in the Files tab, in a short scrolling well under its row.
struct FilePreview: View {
    /// The skill folder, and the file's path inside it.
    let root: URL
    let path: String
    @State private var preview: FilePreviewReader.Preview?

    var body: some View {
        Group {
            switch preview {
            case .text(let text, let truncated):
                VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                    if text.isEmpty {
                        Text("This file is empty.").foregroundStyle(AtlasColor.muted)
                    } else {
                        AtlasCard(fill: AtlasColor.inset) {
                            ScrollView { CodeTextView(path: path, text: text) }
                                .frame(maxHeight: 420)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if truncated {
                        Text("Showing the first \(ByteCountFormatter.string(fromByteCount: Int64(FilePreviewReader.limit), countStyle: .file)).")
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                    } else if text.utf8.count > CodeLanguage.maxHighlightBytes {
                        Text("Shown without colour because the file is large.")
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                    }
                }
            case .binary:
                Label("Atlas can’t show this file as text.", systemImage: "doc")
                    .foregroundStyle(AtlasColor.muted)
            case .unreadable(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
            case nil:
                AtlasProgress("Reading \(path)…")
            }
        }
        .font(AtlasFont.body)
        .task(id: root.appending(path: path)) { preview = await FilePreviewReader.read(root: root, path: path) }
    }
}

#if DEBUG
/// Snapshot hook: the file the Files tab opens on its own, so the capture shows a preview.
@MainActor
enum CodeHighlightSnapshot {
    static var expandPath: String?
}

extension LibraryView {
    /// `ATLAS_SNAPSHOT_ONLY=highlight`: a script open in the Files tab and a code diff, light and dark.
    func runHighlightSnapshots() async {
        await runHiddenCharacterChecks()
        // The first library skill with a file that gets colour, preferring a script over data.
        var picked: (Skill, PackageEntry)?
        for skill in model.skills where !skill.isCacheOnly {
            guard let inventory = try? await model.library.inventory(folder: skill.locations[0].folder) else { continue }
            let code = inventory.entries.filter { $0.kind == .file && $0.size < 40_000 && CodeLanguage.detect(path: $0.path) != nil }
            if let entry = code.first(where: { !["json", "yaml"].contains(CodeLanguage.detect(path: $0.path)) }) ?? code.first {
                picked = (skill, entry)
                if CodeLanguage.detect(path: entry.path).map({ !["json", "yaml"].contains($0) }) == true { break }
            }
        }
        guard let (skill, entry) = picked else { return }

        // A changed copy of the package in the scratch area, so the diff has code on both sides.
        let scratch = FileManager.default.temporaryDirectory.appending(path: "atlas-highlight-\(UUID().uuidString)")
        let source = skill.locations[0].folder.resolvingSymlinksInPath()
        let changed = scratch.appending(path: source.lastPathComponent)
        var difference: PackageDifference?
        if (try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil,
           (try? FileManager.default.copyItem(at: source, to: changed)) != nil,
           let original = try? String(contentsOf: changed.appending(path: entry.path), encoding: .utf8) {
            var lines = original.components(separatedBy: "\n")
            let comment = ["python": "#", "bash": "#", "yaml": "#", "ruby": "#"][CodeLanguage.detect(path: entry.path, firstLine: lines.first?[...]) ?? ""] ?? "//"
            let middle = min(lines.count, max(1, lines.count / 3))
            // Edit the next line with code on it, so the diff shows a removed and an added version.
            if let edited = lines[middle...].firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).count > 8 }) {
                lines[edited] += " \(comment) edited"
            }
            lines.insert("\(comment) Changed for the highlight snapshot", at: middle)
            try? lines.joined(separator: "\n").write(to: changed.appending(path: entry.path), atomically: true, encoding: .utf8)
            difference = try? await model.library.compare(source, changed)
        }

        filter = .all
        model.selectedSkillID = skill.id
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            SnapshotCapture.prepareWindow(width: 1240, height: 860)
            CodeHighlightSnapshot.expandPath = entry.path
            model.inspectorTab = .overview
            await SnapshotCapture.settle(0.5)
            model.inspectorTab = .files
            await SnapshotCapture.settle(2)
            SnapshotCapture.capture("highlight-files-\(mode)")
            CodeHighlightSnapshot.expandPath = nil

            if let difference, let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) {
                let sheet = NSWindow(contentViewController: NSHostingController(rootView:
                    DiffSheet(title: "Compare With Changed Copy", subtitle: entry.path, difference: difference,
                              oldLabel: "This Copy", newLabel: "Changed Copy")))
                window.beginSheet(sheet, completionHandler: nil)
                await SnapshotCapture.settle(2)
                SnapshotCapture.capture("highlight-diff-\(mode)")
                window.endSheet(sheet)
                await SnapshotCapture.settle(0.6)
            }
        }
        model.inspectorTab = .overview
        try? FileManager.default.removeItem(at: scratch)
    }

    /// A scratch skill with a "Trojan Source" line (U+202E and friends) and a subfolder swapped for a
    /// link. Writes `highlight-checks.txt` (PASS/FAIL per check) and captures the preview and a diff
    /// through the same views the Files tab and compare sheet use.
    private func runHiddenCharacterChecks() async {
        let scratch = FileManager.default.temporaryDirectory.appending(path: "atlas-hidden-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let before = scratch.appending(path: "before"), after = scratch.appending(path: "after")
        let outside = scratch.appending(path: "outside"), plain = scratch.appending(path: "plain")
        let trojan = "#!/usr/bin/env python3\naccess_level = \"user\"\n"
            + "if access_level != \"user\u{202E} \u{2066}# Check if admin\u{2069} \u{2066}\":\n"
            + "    print(\"You are an admin.\")\nzero\u{200B}width = 1  # tag: \u{E0041}\u{E0042}\n"
        var report: [String] = []
        func check(_ name: String, _ ok: Bool) { report.append("\(ok ? "PASS" : "FAIL")  \(name)") }
        do {
            let manager = FileManager.default
            for folder in [before, after, outside, plain] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }
            try trojan.write(to: before.appending(path: "trojan.py"), atomically: true, encoding: .utf8)
            try (trojan + "print(\"\u{202E}evil\u{202C}\")\n").write(to: after.appending(path: "trojan.py"), atomically: true, encoding: .utf8)
            try manager.createDirectory(at: before.appending(path: "real"), withIntermediateDirectories: true)
            try "plain".write(to: before.appending(path: "real/notes.txt"), atomically: true, encoding: .utf8)
            try "secret".write(to: outside.appending(path: "id_rsa"), atomically: true, encoding: .utf8)
            try manager.createSymbolicLink(at: before.appending(path: "sub"), withDestinationURL: outside)
            try manager.createSymbolicLink(at: before.appending(path: "link.txt"), withDestinationURL: outside.appending(path: "id_rsa"))
            try trojan.write(to: plain.appending(path: "trojan.py"), atomically: true, encoding: .utf8)
        } catch {
            report.append("FAIL  setting up the scratch skill: \(error)")
        }

        // Reader: the root is passed as the inventory passes it (resolvingSymlinksInPath turns /private/var into /var).
        let root = before.resolvingSymlinksInPath()
        if case .text(let text, _) = FilePreviewReader.readNow(root: root, path: "trojan.py") {
            check("trojan.py reads as text, U+202E intact (content unchanged)", text == trojan)
        } else { check("trojan.py reads as text", false) }
        if case .text = FilePreviewReader.readNow(root: root, path: "real/notes.txt") { check("file in a real subfolder reads", true) } else { check("file in a real subfolder reads", false) }
        if case .unreadable = FilePreviewReader.readNow(root: root, path: "sub/id_rsa") { check("sub/id_rsa through a linked subfolder is refused", true) } else { check("sub/id_rsa through a linked subfolder is refused", false) }
        if case .unreadable = FilePreviewReader.readNow(root: root, path: "link.txt") { check("linked file is refused", true) } else { check("linked file is refused", false) }
        if case .unreadable = FilePreviewReader.readNow(root: root, path: "../outside/id_rsa") { check("../ path is refused", true) } else { check("../ path is refused", false) }

        // Display: coloured lines keep their colours and show markers; plain lines show markers too.
        let lines = trojan.split(separator: "\n", omittingEmptySubsequences: false)
        let coloured = await CodeHighlighter.shared.highlight(trojan, language: "python", dark: false)
        check("highlighter keeps the line count", coloured?.count == lines.count)
        if let coloured, coloured.count > 2 {
            let revealed = HiddenCharacters.reveal(coloured[2])
            let shown = String(revealed.characters)
            check("coloured line shows ⟨U+202E⟩, ⟨U+2066⟩, ⟨U+2069⟩: \(shown)",
                  shown.contains("⟨U+202E⟩") && shown.contains("⟨U+2066⟩") && shown.contains("⟨U+2069⟩") && !HiddenCharacters.contains(shown))
            check("coloured line keeps its syntax colours", revealed.runs.contains { $0.foregroundColor != nil && $0.foregroundColor != .orange })
            check("original coloured line matches the file line", String(coloured[2].characters) == String(lines[2]))
            let tags = String(HiddenCharacters.reveal(coloured[4]).characters)
            check("zero-width space and tag characters shown: \(tags)", tags.contains("⟨U+200B⟩") && tags.contains("⟨U+E0041⟩"))
        }
        check("lines without hidden characters are untouched", HiddenCharacters.reveal(AttributedString("plain")) == AttributedString("plain"))

        if let folder = SnapshotCapture.folder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? (report.joined(separator: "\n") + "\n").write(to: folder.appending(path: "highlight-checks.txt"), atomically: true, encoding: .utf8)
        }

        // Only trojan.py on both sides, so the sheet opens on its diff.
        let difference = try? await model.library.compare(plain, after)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.sheetParent == nil }) else { return }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSApp.appearance = NSAppearance(named: appearance)
            let mode = appearance == .aqua ? "light" : "dark"
            SnapshotCapture.prepareWindow(width: 1240, height: 860)
            let preview = NSWindow(contentViewController: NSHostingController(rootView:
                FilePreview(root: root, path: "trojan.py")
                    .padding(AtlasSpace.l)
                    .frame(width: 760, height: 260, alignment: .topLeading)
                    .background(AtlasColor.canvas)))
            window.beginSheet(preview, completionHandler: nil)
            await SnapshotCapture.settle(1.5)
            SnapshotCapture.capture("highlight-hidden-preview-\(mode)")
            window.endSheet(preview)
            await SnapshotCapture.settle(0.4)
            if let difference {
                let sheet = NSWindow(contentViewController: NSHostingController(rootView:
                    DiffSheet(title: "Hidden Characters", subtitle: "trojan.py", difference: difference)))
                window.beginSheet(sheet, completionHandler: nil)
                await SnapshotCapture.settle(1.5)
                SnapshotCapture.capture("highlight-hidden-diff-\(mode)")
                window.endSheet(sheet)
                await SnapshotCapture.settle(0.4)
            }
        }
    }
}
#endif
