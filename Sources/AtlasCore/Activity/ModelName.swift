import Foundation

/// Readable names for the model identifiers agents write to their logs, such as
/// `claude-opus-4-5-20251101` → "Claude Opus 4.5" or `gpt-5.1-codex` → "GPT-5.1 Codex".
/// Unknown shapes come back tidied rather than guessed at: words capitalised, dates dropped.
public enum ModelName {
    public static func display(_ identifier: String) -> String {
        var id = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return "Unknown model" }
        // Provider prefixes some agents add: "anthropic/claude-…", "openai/gpt-…", "models/gemini-…".
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        var parts = id.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).map(String.init)
        // A trailing release date (20251101) or "latest" says nothing a person needs here.
        while let last = parts.last, (last.count == 8 && last.allSatisfy(\.isNumber)) || last.lowercased() == "latest" {
            parts.removeLast()
        }
        guard let family = parts.first?.lowercased() else { return identifier }

        if family == "gpt" || family.hasPrefix("gpt") {
            // gpt-5.1-codex-max → GPT-5.1 Codex Max; gpt-4o → GPT-4o
            let rest = Array(parts.dropFirst())
            let version = family == "gpt" ? (rest.first ?? "") : String(family.dropFirst(3))
            let words = (family == "gpt" ? Array(rest.dropFirst()) : rest).map(word)
            return (["GPT-" + version] + words).joined(separator: " ")
        }
        if family.count <= 3, family.first == "o", family.dropFirst().allSatisfy(\.isNumber) {
            // o3, o4-mini
            return ([family] + parts.dropFirst().map(word)).joined(separator: " ")
        }
        // claude-opus-4-5 → Claude Opus 4.5; gemini-2.5-pro → Gemini 2.5 Pro
        var words: [String] = []
        var version: [String] = []
        func flush() {
            if !version.isEmpty { words.append(version.joined(separator: ".")); version = [] }
        }
        for part in parts {
            if part.allSatisfy(\.isNumber) || part.first?.isNumber == true && part.contains(".") {
                version.append(part)
            } else {
                flush()
                words.append(word(part))
            }
        }
        flush()
        return words.joined(separator: " ")
    }

    private static func word(_ part: String) -> String {
        let lower = part.lowercased()
        let upper = ["gpt", "glm", "llm", "ai"]
        if upper.contains(lower) { return lower.uppercased() }
        return lower.prefix(1).uppercased() + lower.dropFirst()
    }
}
