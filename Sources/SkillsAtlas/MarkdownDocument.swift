import AtlasCore
import SwiftUI

/// Renders SKILL.md bodies as readable blocks. Not a full CommonMark engine: headings, lists,
/// quotes, rules, fenced code and tables cover what skill instructions use in practice.
struct MarkdownDocument: View {
    let source: String

    private enum Block: Hashable {
        case heading(Int, String)
        case paragraph(String)
        case item(marker: String, text: String, depth: Int)
        case quote(String)
        case code(String)
        case rule
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.parse(source).enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func view(for block: Block) -> some View {
        switch block {
        case .heading(let level, let text):
            // Level 2 and below share body size; weight carries the step (semibold, then medium).
            let size: AtlasFont.Size = level == 1 ? .heading : .body
            inline(text, size: size, weight: level <= 2 ? .semibold : .medium)
                .padding(.top, level <= 2 ? 10 : AtlasSpace.xs)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            inline(text).lineSpacing(3)
        case .item(let marker, let text, let depth):
            HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
                Text(marker)
                    .font(AtlasFont.detail)
                    .help(marker == "☐" ? "Unchecked task in the instructions" : (marker == "☑" ? "Checked task in the instructions" : ""))
                    .foregroundStyle(AtlasColor.muted)
                    .frame(minWidth: 14, alignment: .trailing)
                inline(text).lineSpacing(3)
            }
            .padding(.leading, CGFloat(depth) * 18)
        case .quote(let text):
            inline(text)
                .foregroundStyle(AtlasColor.muted)
                .padding(.leading, AtlasSpace.m)
                .overlay(alignment: .leading) { Rectangle().fill(AtlasColor.border).frame(width: 3) }
        case .code(let text):
            ScrollView(.horizontal) {
                Text(verbatim: text)
                    .font(AtlasFont.code)
                    .fixedSize(horizontal: true, vertical: true)
                    .padding(AtlasSpace.m)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous).strokeBorder(AtlasColor.border))
            .help("Code or a command from the instructions. Select it to copy.")
        case .rule:
            AtlasDivider().padding(.vertical, AtlasSpace.xs)
        }
    }

    private func inline(_ text: String, size: AtlasFont.Size = .body, weight: AtlasFont.Weight = .regular) -> Text {
        let font = AtlasFont.sans(size, weight: weight)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attributed = try? AttributedString(markdown: text, options: options) {
            // Skill text is untrusted: only web and mail links stay clickable.
            var safe = LinkPolicy.sanitized(attributed)
            for run in safe.runs {
                guard var intent = run.inlinePresentationIntent else { continue }
                // Keep Markdown's emphasis on the same weight scale as the app's labels.
                if intent.remove(.stronglyEmphasized) != nil {
                    safe[run.range].inlinePresentationIntent = intent
                    safe[run.range].font = AtlasFont.sans(size, weight: .semibold)
                }
                if intent.contains(.code) {
                    safe[run.range].font = AtlasFont.code
                    safe[run.range].backgroundColor = AtlasColor.fill
                }
            }
            return Text(safe).font(font)
        }
        return Text(verbatim: text).font(font)
    }

    private static func parse(_ source: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var fence = ""

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }

        for row in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let raw = String(row)
            let line = raw.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if line.hasPrefix(fence), let lines = code {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code?.append(raw)
                }
                continue
            }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                fence = String(line.prefix(3))
                code = []
            } else if line.isEmpty {
                flush()
            } else if let level = heading(line) {
                flush()
                blocks.append(.heading(level, String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)))
            } else if ["---", "***", "___"].contains(line) {
                flush()
                blocks.append(.rule)
            } else if line.hasPrefix(">") {
                flush()
                blocks.append(.quote(String(line.dropFirst()).trimmingCharacters(in: .whitespaces)))
            } else if line.hasPrefix("|") {
                // Tables keep their columns aligned as monospaced text.
                flush()
                if case .code(let previous)? = blocks.last, previous.hasPrefix("|") {
                    blocks[blocks.count - 1] = .code(previous + "\n" + line)
                } else {
                    blocks.append(.code(line))
                }
            } else if let item = listItem(raw) {
                flush()
                blocks.append(item)
            } else {
                paragraph.append(line)
            }
        }
        flush()
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        return blocks
    }

    private static func heading(_ line: String) -> Int? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return hashes
    }

    private static func listItem(_ raw: String) -> Block? {
        let indent = raw.prefix(while: { $0 == " " || $0 == "\t" }).count
        let line = raw.trimmingCharacters(in: .whitespaces)
        let depth = min(indent / 2, 4)
        for bullet in ["- ", "* ", "+ "] where line.hasPrefix(bullet) {
            var text = String(line.dropFirst(2))
            var marker = "•"
            if text.hasPrefix("[ ] ") { marker = "☐"; text.removeFirst(4) }
            else if text.lowercased().hasPrefix("[x] ") { marker = "☑"; text.removeFirst(4) }
            return .item(marker: marker, text: text, depth: depth)
        }
        let digits = line.prefix(while: \.isNumber)
        if !digits.isEmpty, digits.count <= 3, line.dropFirst(digits.count).hasPrefix(". ") {
            return .item(marker: "\(digits).", text: String(line.dropFirst(digits.count + 2)), depth: depth)
        }
        return nil
    }
}
