import CryptoKit
import Darwin
import Foundation

/// A literal command found on disk. A preview only fetches these URLs after the person opens it.
public struct HealthScriptPin: Hashable, Sendable {
    public let url: URL
    public let itemID: String
    let folder: URL
    let fingerprint: String
    let findingID: String
    let sourcePath: String
    let line: Int
    let sourceLine: String
}

enum ScriptPin {
    struct Command {
        let url: URL
        let interpreter: String
        let range: Range<String.Index>
    }

    // Only fix a single literal command whose curl options affect fetching or progress output.
    // Options that change the method, pass credentials or disable TLS checks require review.
    private static let pipe = NSRegularExpression(
        pattern: #"^[ \t]*(curl[ \t]+(?:(?:-[fsSLq]+|--(?:fail|silent|show-error|location|disable))[ \t]+)*(\"https://[^\" \t]+\"|'https://[^' \t]+'|https://[^ \t]+)[ \t]*\|[ \t]*(sh|bash|zsh|dash|ksh))[ \t]*$"#,
        caseInsensitive: false
    )
    private static let inlineCode = NSRegularExpression(pattern: #"`[^`]+`"#, caseInsensitive: false)
    private static let literalURL = NSRegularExpression(pattern: #"^https://[A-Za-z0-9._~:/?&=%+@,-]+$"#, caseInsensitive: false)
    private static let shellExtensions: Set<String> = ["", "sh", "bash", "zsh", "dash", "ksh", "command", "tool"]

    static func command(in text: String) -> Command? {
        guard text.utf8.count <= SecurityScanner.maxLineLength,
              let match = pipe.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let command = Range(match.range(at: 1), in: text),
              let literal = Range(match.range(at: 2), in: text),
              let interpreter = Range(match.range(at: 3), in: text) else { return nil }
        let value = text[literal]
        let quoted = value.hasPrefix("\"") || value.hasPrefix("'")
        let address = quoted ? String(value.dropFirst().dropLast()) : String(value)
        guard quoted || !address.contains("&"), literalURL.matches(address),
              let url = URL(string: address, encodingInvalidCharacters: false),
              HealthScriptDownloader.isHTTPS(url) else { return nil }
        return Command(url: url, interpreter: String(text[interpreter]), range: command)
    }

    static func command(in file: TextLines, path: String, line: Int) -> Command? {
        let index = line - 1
        guard file.lines.indices.contains(index) else { return nil }
        let text = file.lines[index].content
        // A continuation or here-document may turn this line into data for another command.
        if index > 0, file.lines[index - 1].content.hasSuffix("\\") { return nil }
        if path == "SKILL.md" {
            let lines = file.lines.prefix(line).map { Substring($0.content) }
            if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
               !lines.dropFirst().contains(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
                return nil
            }
            if MarkdownLines(lines).lines.last?.inFence == true { return command(in: text) }
            if let command = command(in: text) { return command }
            let spans = inlineCode.matches(in: text, range: NSRange(text.startIndex..., in: text))
            let commands = spans.compactMap { span -> Command? in
                guard let range = Range(span.range, in: text) else { return nil }
                let start = text.index(after: range.lowerBound)
                let code = String(text[start..<text.index(before: range.upperBound)])
                guard let command = command(in: code) else { return nil }
                let lower = text.index(start, offsetBy: code.distance(from: code.startIndex, to: command.range.lowerBound))
                let upper = text.index(lower, offsetBy: code.distance(from: command.range.lowerBound, to: command.range.upperBound))
                return Command(url: command.url, interpreter: command.interpreter, range: lower..<upper)
            }
            return commands.count == 1 ? commands.first : nil
        }
        guard path.hasPrefix("scripts/"), shellExtensions.contains((path as NSString).pathExtension.lowercased()),
              !file.lines.prefix(index).contains(where: { $0.content.contains("<<") }) else { return nil }
        return command(in: text)
    }

    /// Puts the metadata after a shebang so the saved script still starts with its interpreter.
    static func annotated(_ text: String, url: URL) -> String {
        let digest = SHA256.hash(data: Data(text.utf8)).hex
        let metadata = "# Source: \(url.absoluteString)\n# SHA-256: \(digest)\n"
        var lines = TextLines(text)
        guard lines.lines.first?.content.hasPrefix("#!") == true else { return metadata + text }
        let first = lines.lines.removeFirst()
        return first.content + (first.ending.isEmpty ? "\n" : first.ending) + metadata + lines.text
    }

    static func destination(for url: URL, occupied: inout Set<String>) -> String {
        let base = (url.lastPathComponent as NSString).deletingPathExtension.lowercased()
        let name = String(base.replacingOccurrences(of: "[^a-z0-9_-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_")).prefix(60))
        let stem = name.isEmpty ? "pinned-script" : name
        var path = "scripts/\(stem).sh"
        var suffix = 2
        while !occupied.insert(path.lowercased()).inserted {
            path = "scripts/\(stem)-\(suffix).sh"
            suffix += 1
        }
        return path
    }
}

public struct HealthFixPreview: Sendable {
    public let fixes: [HealthFix]
    public let messages: [String]
}

extension HealthItem {
    func scriptPins(in location: SkillLocation) -> [HealthScriptPin] {
        guard location.canBeFixedByAtlas, paths.contains(location.folder.path), let fingerprint = location.fingerprint else {
            return []
        }
        var info = stat()
        let scripts = location.folder.appending(path: "scripts")
        if lstat(scripts.path, &info) == 0, (info.st_mode & S_IFMT) != S_IFDIR { return [] }

        let candidates = findings.filter { $0.rule == .remotePipeToShell }
        return Dictionary(grouping: candidates) { $0.file ?? "" }.flatMap { path, matches in
            guard path == "SKILL.md" || path.hasPrefix("scripts/"),
                  let text = HealthFixPlanner.readText(root: location.folder, path: path) else { return [HealthScriptPin]() }
            let file = TextLines(text)
            return Dictionary(grouping: matches, by: \.line).compactMap { line, findings in
                guard findings.count == 1, let finding = findings.first, let line,
                      let command = ScriptPin.command(in: file, path: path, line: line) else { return nil }
                return HealthScriptPin(url: command.url, itemID: id, folder: location.folder, fingerprint: fingerprint,
                                       findingID: finding.id, sourcePath: path, line: line, sourceLine: file.lines[line - 1].content)
            }
        }
    }
}

extension Library {
    /// Checks fix availability using local files only. The returned URLs are named in the preview.
    nonisolated public func healthScriptPins(for items: [HealthItem], catalog: Catalog) -> [HealthScriptPin] {
        let skills = Dictionary(catalog.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.filter { $0.findings.contains { $0.rule == .remotePipeToShell } }.flatMap { item in
            item.skillIDs.compactMap { skills[$0] }.flatMap(\.locations).flatMap { item.scriptPins(in: $0) }
        }
    }

    /// Downloads each requested URL once, then runs the usual package trial with those exact bytes.
    nonisolated public func previewHealthFixes(for items: [HealthItem], catalog: Catalog, pins: [HealthScriptPin],
                                              downloader: any HealthScriptDownloading = HealthScriptDownloader()) async throws -> HealthFixPreview {
        try Task.checkCancellation()
        var downloads: [HealthScriptPin: String] = [:]
        var messages: [String] = []
        let itemIDs = Set(items.map(\.id))
        let pins = pins.filter { itemIDs.contains($0.itemID) }
        if !pins.isEmpty {
            let folders = Dictionary(grouping: pins, by: \.folder)
            let current = folders.flatMap { folder, targets -> [HealthScriptPin] in
                guard let inventory = try? PackageScanner.inventory(of: folder),
                      inventory.totalBytes <= Self.maxFixablePackageBytes,
                      let fingerprint = inventory.fingerprint else { return [] }
                return targets.filter { $0.fingerprint == fingerprint }
            }
            if current.count != pins.count {
                messages.append("A skill changed after Health checked it. Check Again to review its current download.")
            }
            let byURL = Dictionary(grouping: current, by: \.url)
            for (url, targets) in byURL.sorted(by: { $0.key.absoluteString < $1.key.absoluteString }) {
                try Task.checkCancellation()
                do {
                    let data = try await downloader.download(from: url)
                    let text = try HealthScriptDownloader.scriptText(data)
                    for pin in targets { downloads[pin] = text }
                } catch {
                    try Task.checkCancellation()
                    messages.append("\(url.host() ?? "Script download"): \(error.localizedDescription)")
                }
            }
        }
        try Task.checkCancellation()
        let fixes = healthFixes(for: items, catalog: catalog, downloadedPins: downloads)
        if downloads.keys.contains(where: { pin in
            !fixes.contains { $0.folder == pin.folder && $0.resolvedFindingIDs.contains(pin.findingID) }
        }) {
            messages.append("Atlas couldn’t prepare every pin safely. Check that the skill hasn’t changed and try again.")
        }
        return HealthFixPreview(fixes: fixes, messages: messages)
    }
}
