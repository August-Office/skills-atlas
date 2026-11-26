import Foundation

/// Replaces common credential shapes in text from a skill before `atlas mcp` returns it, so a
/// prompt injection can't use the server to collect keys that ended up in a skill's files.
///
/// Patterns are anchored on fixed prefixes with bounded, non-nested quantifiers, so matching stays
/// linear in practice; PEM blocks are found with plain substring search. Obvious placeholders are
/// left alone: a match with a whole token (split on `-`, `_` and `.`) that reads `example`, `your`,
/// `replace`, `placeholder`, `dummy` or `xxxx` in any case, or an uppercase run that is exactly one of
/// those words other than `XXXX` (`AKIAIOSFODNN7EXAMPLE`), or whose body after the fixed prefix is one character
/// repeated (`sk-ant-api03-XXXXXXXX`). A word that merely appears inside a random string, such as
/// `your` in a JWT segment, doesn't count.
enum SecretRedactor {
    struct Result {
        let text: String
        let count: Int
    }

    private struct Pattern {
        let kind: String
        let regex: NSRegularExpression
    }

    // Order matters: the Anthropic and Stripe shapes before the generic `sk-` one.
    private static let patterns: [Pattern] = [
        ("AWS access key", #"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#),
        ("GitHub token", #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{36,255}\b"#),
        ("GitHub token", #"\bgithub_pat_[A-Za-z0-9_]{22,255}\b"#),
        ("Anthropic key", #"\bsk-ant-[A-Za-z0-9_\-]{20,300}"#),
        ("Stripe key", #"\b(?:sk|rk)_live_[A-Za-z0-9]{16,200}\b"#),
        ("OpenAI key", #"\bsk-(?:proj-|svcacct-|admin-)?[A-Za-z0-9_\-]{20,300}"#),
        ("Slack token", #"\bxox[abprs]-[A-Za-z0-9\-]{10,200}"#),
        ("Google API key", #"\bAIza[0-9A-Za-z_\-]{35}(?![0-9A-Za-z_\-])"#),
        ("JWT", #"\beyJ[A-Za-z0-9_\-]{8,2000}\.eyJ[A-Za-z0-9_\-]{8,4000}\.[A-Za-z0-9_\-]{8,2000}"#),
    ].map { kind, pattern in
        // The patterns are constants; a typo is a programming error caught by the tests.
        Pattern(kind: kind, regex: try! NSRegularExpression(pattern: pattern))
    }

    private static let placeholderWords: Set<String> = ["EXAMPLE", "YOUR", "REPLACE", "PLACEHOLDER", "DUMMY", "XXXX"]

    /// Fixed prefixes of the patterns above, longest first, so the repeated-character test looks
    /// only at the random part.
    private static let prefixes = [
        "sk-ant-api03-", "sk-ant-admin01-", "sk-svcacct-", "sk-admin-", "github_pat_", "sk-proj-", "sk-ant-",
        "sk_live_", "rk_live_", "xoxa-", "xoxb-", "xoxp-", "xoxr-", "xoxs-",
        "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "AKIA", "ASIA", "AIza", "sk-", "eyJ",
    ]

    static func isPlaceholder(_ match: Substring) -> Bool {
        let separators: (Character) -> Bool = { $0 == "-" || $0 == "_" || $0 == "." }
        for token in match.split(whereSeparator: separators) {
            if placeholderWords.contains(token.uppercased()) { return true }
            // Uppercase runs, split by anything else: AKIAIOSFODNN7EXAMPLE has the run EXAMPLE.
            // Not XXXX: four X's turn up in random base64, and X-only placeholders are caught by
            // the repeated-character test below.
            for run in token.split(whereSeparator: { !("A"..."Z").contains($0) })
            where run != "XXXX" && placeholderWords.contains(String(run)) {
                return true
            }
        }
        let prefix = prefixes.first { match.hasPrefix($0) } ?? ""
        let body = match.dropFirst(prefix.count).filter { !separators($0) }
        return Set(body).count <= 1
    }

    static func redact(_ text: String) -> Result {
        var text = text
        var count = 0
        redactPrivateKeys(&text, count: &count)
        for pattern in patterns {
            let ns = text as NSString
            let matches = pattern.regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            var output = ""
            var last = 0
            for match in matches {
                let found = ns.substring(with: match.range)
                output += ns.substring(with: NSRange(location: last, length: match.range.location - last))
                if isPlaceholder(Substring(found)) {
                    output += found
                } else {
                    output += "[redacted \(pattern.kind)]"
                    count += 1
                }
                last = match.range.location + match.range.length
            }
            output += ns.substring(from: last)
            text = output
        }
        return Result(text: text, count: count)
    }

    /// `-----BEGIN … PRIVATE KEY-----` through its END line, or to the next blank line when the
    /// block isn't closed.
    private static func redactPrivateKeys(_ text: inout String, count: inout Int) {
        var searchStart = text.startIndex
        while let begin = text.range(of: "-----BEGIN ", range: searchStart..<text.endIndex) {
            guard let headerEnd = text.range(of: "-----", range: begin.upperBound..<text.endIndex),
                  text.distance(from: begin.upperBound, to: headerEnd.lowerBound) <= 60,
                  text[begin.upperBound..<headerEnd.lowerBound].hasSuffix("PRIVATE KEY")
            else {
                searchStart = begin.upperBound
                continue
            }
            let end: String.Index
            if let close = text.range(of: "-----END ", range: headerEnd.upperBound..<text.endIndex),
               let closeEnd = text.range(of: "-----", range: close.upperBound..<text.endIndex) {
                end = closeEnd.upperBound
            } else if let blank = text.range(of: "\n\n", range: headerEnd.upperBound..<text.endIndex) {
                end = blank.lowerBound
            } else {
                end = text.endIndex
            }
            let replacement = "[redacted private key]"
            text.replaceSubrange(begin.lowerBound..<end, with: replacement)
            count += 1
            searchStart = text.index(begin.lowerBound, offsetBy: replacement.count)
        }
    }
}
