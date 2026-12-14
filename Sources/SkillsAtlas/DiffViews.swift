import AtlasCore
import SwiftUI

/// File-by-file and line-by-line differences between two package versions.
///
/// A file list sits next to the selected file's line diff. Markers (+ / −) carry the meaning, the
/// tint only reinforces it, matching `InstructionDiff`.
struct PackageDifferenceView: View {
    let difference: PackageDifference
    /// Names the two sides in the legend, such as "Current Copy" and "New Version".
    var oldLabel = "Current Copy"
    var newLabel = "New Version"
    @State private var selection: String?

    private var selected: FileDifference? {
        difference.files.first { $0.id == selection } ?? difference.files.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            DiffSummary(difference: difference)
            if difference.isIdentical {
                Label("The files are identical.", systemImage: "equal")
                    .foregroundStyle(AtlasColor.muted)
            } else {
                HStack(alignment: .top, spacing: 12) {
                    fileList.frame(width: 230)
                    if let selected {
                        FileDiffView(file: selected, oldLabel: oldLabel, newLabel: newLabel)
                            .id(selected.id)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
    }

    private var fileList: some View {
        AtlasCard(fill: AtlasColor.inset) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(difference.files) { file in
                        Button { selection = file.id } label: {
                            FileDifferenceRow(file: file)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AtlasRowButtonStyle())
                        .background(file.id == selected?.id ? AtlasColor.selected : .clear, in: RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous))
                        .accessibilityAddTraits(file.id == selected?.id ? .isSelected : [])
                    }
                }
                .padding(AtlasSpace.s)
            }
        }
    }
}

/// "2 changed · 1 added · 14 unchanged".
struct DiffSummary: View {
    let difference: PackageDifference

    var body: some View {
        Text(Self.text(difference))
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
    }

    static func text(_ difference: PackageDifference) -> String {
        var parts: [String] = []
        if !difference.modified.isEmpty { parts.append("\(difference.modified.count) changed") }
        if !difference.added.isEmpty { parts.append("\(difference.added.count) added") }
        if !difference.removed.isEmpty { parts.append("\(difference.removed.count) removed") }
        parts.append("\(difference.unchangedCount) unchanged")
        return parts.joined(separator: " · ")
    }
}

/// One file in a difference list: what happened to it and how many lines changed.
struct FileDifferenceRow: View {
    let file: FileDifference

    var body: some View {
        let lines = file.hunks.flatMap(\.lines)
        let added = lines.count { $0.kind == .added }
        let removed = lines.count { $0.kind == .removed }
        HStack(spacing: 7) {
            Image(systemName: icon)
                .foregroundStyle(AtlasColor.muted)
                .frame(width: 14)
                .help(file.status.rawValue.capitalized)
                .accessibilityLabel(file.status.rawValue.capitalized)
            Text(file.path)
                .font(AtlasFont.metadata)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(file.path)
            Spacer(minLength: 4)
            if file.isBinary {
                Text("Binary").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            } else if added + removed > 0 {
                Text("+\(added) −\(removed)")
                    .font(AtlasFont.metadata)
                    .monospacedDigit()
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize()
            }
        }
    }

    private var icon: String {
        switch file.status {
        case .added: "plus.circle"
        case .removed: "minus.circle"
        case .modified: "pencil.circle"
        }
    }
}

/// Line diff for one file, from `TextDiff` hunks.
struct FileDiffView: View {
    let file: FileDifference
    var oldLabel = "Current Copy"
    var newLabel = "New Version"
    @Environment(\.colorScheme) private var colorScheme
    /// Every hunk line coloured on its own, in hunk order. Nil until ready, or when the file stays plain.
    @State private var coloured: [AttributedString]?

    private var allLines: [DiffLine] { file.hunks.flatMap(\.lines) }

    /// What the colouring depends on: if the file changes while the view keeps its identity, it runs again.
    private struct ColourKey: Equatable {
        let dark: Bool
        let path: String
        let lines: [String]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                legend("−", oldLabel, tint: .red)
                legend("+", newLabel, tint: .green)
                Spacer(minLength: 0)
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            if file.executableChanged {
                Label("The executable permission changed.", systemImage: "terminal")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            if file.path.hasSuffix("/") {
                Label(file.status == .added ? "Empty folder added." : "Empty folder removed.", systemImage: "folder")
                    .foregroundStyle(AtlasColor.muted)
            } else if file.isBinary {
                Label(binaryText, systemImage: "doc")
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if file.hunks.isEmpty {
                Text(file.executableChanged ? "The content is the same." : "This file is empty.")
                    .foregroundStyle(AtlasColor.muted)
            } else {
                AtlasCard(fill: AtlasColor.inset) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            let starts = file.hunks.reduce(into: [0]) { $0.append($0.last! + $1.lines.count) }
                            ForEach(Array(file.hunks.enumerated()), id: \.offset) { index, hunk in
                                hunkHeader(hunk)
                                ForEach(Array(hunk.lines.enumerated()), id: \.offset) { offset, line in
                                    lineView(line, coloured: colouredLine(starts[index] + offset, line))
                                }
                            }
                        }
                        .padding(.bottom, 6)
                    }
                }
            }
        }
        .task(id: ColourKey(dark: colorScheme == .dark, path: file.path, lines: allLines.map(\.text))) {
            coloured = nil
            guard !file.isBinary, !file.hunks.isEmpty else { return }
            let lines = allLines
            let language = CodeLanguage.detect(path: file.path, firstLine: lines.first { $0.oldLine == 1 || $0.newLine == 1 }?.text[...])
            let result = await CodeHighlighter.shared.highlight(lines: lines.map(\.text), language: language, dark: colorScheme == .dark)
            guard !Task.isCancelled else { return }
            coloured = result
        }
    }

    /// The coloured version of hunk line `index`, only when it has exactly that line's characters.
    private func colouredLine(_ index: Int, _ line: DiffLine) -> AttributedString? {
        guard let coloured, coloured.indices.contains(index),
              String(coloured[index].characters) == line.text else { return nil }
        return coloured[index]
    }

    private var binaryText: String {
        let size = { (bytes: Int64?) in bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "none" }
        return "Atlas can’t show lines for this file. Size \(size(file.oldSize)) → \(size(file.newSize))."
    }

    private func legend(_ marker: String, _ label: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            DiffLegendMarker(marker: marker, tint: tint)
            Text(label).lineLimit(1)
        }
    }

    private func hunkHeader(_ hunk: DiffHunk) -> some View {
        let end = hunk.newStart + max(hunk.newCount - 1, 0)
        let text = hunk.newCount == 0 ? "Removed near line \(hunk.newStart)"
            : (hunk.newStart == end ? "Line \(hunk.newStart)" : "Lines \(hunk.newStart)–\(end)")
        return Text(text)
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AtlasSpace.m)
            .padding(.vertical, AtlasSpace.xs)
            .background(AtlasColor.fill)
            .help(hunk.header)
    }

    private func lineView(_ line: DiffLine, coloured: AttributedString?) -> some View {
        let (marker, tint): (String, Color?) = switch line.kind {
        case .context: (" ", nil)
        case .removed: ("−", .red)
        case .added: ("+", .green)
        }
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(line.newLine ?? line.oldLine ?? 0, format: .number.grouping(.never))
                .font(AtlasFont.metadata)
                .monospacedDigit()
                .foregroundStyle(AtlasColor.muted)
                .frame(width: 34, alignment: .trailing)
                .accessibilityHidden(true)
            Text(marker)
                .foregroundStyle(tint ?? AtlasColor.muted)
                .frame(width: 12)
                .accessibilityLabel(line.kind == .added ? "Added" : (line.kind == .removed ? "Removed" : ""))
            Group {
                if let coloured, !line.text.isEmpty {
                    // Unchanged lines step back so the added and removed ones lead, as they do uncoloured.
                    Text(HiddenCharacters.reveal(coloured)).opacity(line.kind == .context ? 0.7 : 1)
                } else {
                    HiddenCharacters.text(line.text[...])
                }
            }
            .foregroundStyle(line.kind == .context ? AtlasColor.muted : AtlasColor.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(AtlasFont.code)
        .textSelection(.enabled)
        .padding(.horizontal, AtlasSpace.s)
        .padding(.vertical, 1)
        .background(tint.map { $0.opacity(0.12) } ?? .clear)
    }
}

/// The tinted − or + square that names a side in a diff legend.
struct DiffLegendMarker: View {
    let marker: String
    let tint: Color

    var body: some View {
        Text(marker)
            .font(AtlasFont.code)
            .frame(width: 16, height: 16)
            .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
    }
}

/// A sheet that shows a package comparison, with an optional action such as Restore.
struct DiffSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let subtitle: String
    let difference: PackageDifference
    var oldLabel = "Current Copy"
    var newLabel = "Other Copy"
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).atlasHeading().accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PackageDifferenceView(difference: difference, oldLabel: oldLabel, newLabel: newLabel)
                .frame(maxHeight: .infinity, alignment: .top)
            AtlasDivider()
            HStack {
                Spacer()
                Button("Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let actionTitle, let action {
                    Button(actionTitle) {
                        dismiss()
                        action()
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                }
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 820, height: 600)
        .background(AtlasColor.canvas)
    }
}
