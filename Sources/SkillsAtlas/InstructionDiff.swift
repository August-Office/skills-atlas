import SwiftUI

/// Line diff between two SKILL.md files. Markers (+ / −) carry the meaning; the tint only reinforces it.
struct InstructionDiff: View {
    let base: String
    let other: String
    let baseLabel: String
    let otherLabel: String
    @State private var expanded: Set<Int> = []

    struct Line: Hashable {
        enum Kind { case same, removed, added }
        let kind: Kind
        let text: String
    }

    private enum Row: Hashable {
        case line(Line)
        case collapsed(id: Int, count: Int)
    }

    private static let context = 3

    var body: some View {
        let lines = Self.diff(base, other)
        let added = lines.count { $0.kind == .added }
        let removed = lines.count { $0.kind == .removed }

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                legend("−", baseLabel, count: removed, tint: .red)
                    .help("− lines appear only in \(baseLabel), the copy you’re viewing")
                legend("+", otherLabel, count: added, tint: .green)
                    .help("+ lines appear only in \(otherLabel)")
                Spacer(minLength: 0)
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)

            if added == 0 && removed == 0 {
                Label("The instruction text is the same. The files differ only in whitespace or line endings.",
                      systemImage: "equal")
                    .foregroundStyle(AtlasColor.muted)
                    .help("Atlas ignores trailing spaces and Windows line endings when comparing")
            } else {
                AtlasCard(fill: AtlasColor.inset) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(rows(lines).enumerated()), id: \.offset) { _, row in
                            switch row {
                            case .line(let line): lineView(line)
                            case .collapsed(let id, let count):
                                Button {
                                    expanded.insert(id)
                                } label: {
                                    Label("\(count) unchanged \(count == 1 ? "line" : "lines")", systemImage: "arrow.up.and.down")
                                        .font(AtlasFont.caption)
                                        .foregroundStyle(AtlasColor.muted)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, AtlasSpace.m)
                                        .padding(.vertical, 6)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .background(AtlasColor.fill)
                                .help("Show unchanged lines")
                            }
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private func legend(_ marker: String, _ label: String, count: Int, tint: Color) -> some View {
        HStack(spacing: AtlasSpace.xs) {
            Text(marker)
                .font(AtlasFont.code)
                .frame(width: 16, height: 16)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
            Text(label).lineLimit(1).truncationMode(.middle)
            Text("\(count) \(count == 1 ? "line" : "lines")").monospacedDigit().fixedSize()
        }
    }

    private func lineView(_ line: Line) -> some View {
        let (marker, tint): (String, Color?) = switch line.kind {
        case .same: (" ", nil)
        case .removed: ("−", .red)
        case .added: ("+", .green)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(marker)
                .foregroundStyle(tint ?? AtlasColor.muted)
                .frame(width: 12)
                .help(line.kind == .added ? "Only in the other copy" : (line.kind == .removed ? "Only in this copy" : ""))
                .accessibilityLabel(line.kind == .added ? "Added" : (line.kind == .removed ? "Removed" : ""))
            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .foregroundStyle(line.kind == .same ? AtlasColor.muted : AtlasColor.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(AtlasFont.code)
        .textSelection(.enabled)
        .padding(.horizontal, AtlasSpace.m)
        .padding(.vertical, 1)
        .background(tint.map { $0.opacity(0.12) } ?? .clear)
    }

    /// Keeps a few lines of context around each change and folds the rest.
    private func rows(_ lines: [Line]) -> [Row] {
        let changed = lines.indices.filter { lines[$0].kind != .same }
        var visible = Set<Int>()
        for index in changed {
            visible.formUnion(max(0, index - Self.context)...min(lines.count - 1, index + Self.context))
        }
        var rows: [Row] = []
        var index = 0
        while index < lines.count {
            if visible.contains(index) {
                rows.append(.line(lines[index]))
                index += 1
                continue
            }
            let start = index
            while index < lines.count, !visible.contains(index) { index += 1 }
            if expanded.contains(start) {
                rows += lines[start..<index].map { .line($0) }
            } else {
                rows.append(.collapsed(id: start, count: index - start))
            }
        }
        return rows
    }

    static func diff(_ old: String, _ new: String) -> [Line] {
        let split = { (text: String) in
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) == "" ? "" : $0.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
        }
        let a = split(old), b = split(new)
        let changes = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var lines: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) {
                lines.append(Line(kind: .removed, text: a[i])); i += 1
            } else if j < b.count, inserted.contains(j) {
                lines.append(Line(kind: .added, text: b[j])); j += 1
            } else {
                if i < a.count { lines.append(Line(kind: .same, text: a[i])) }
                i += 1; j += 1
            }
        }
        return lines
    }
}
