import AppKit
import AtlasCore
import SwiftUI

/// Lists every file Atlas would copy, flags what deserves a second look, and names what it leaves out.
struct PackageFileList: View {
    let entries: [PackageEntry]
    var excluded: [PackageEntry] = []
    /// When set, rows offer Reveal in Finder.
    var root: URL?
    /// Files whose contents are open under their row. Only offered when `root` is set.
    @State private var open: Set<String> = []

    private var files: [PackageEntry] { entries.filter { $0.kind != .directory } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            LazyVStack(alignment: .leading, spacing: AtlasSpace.xs) {
                ForEach(files) { entry in
                    row(entry)
                    if let root, open.contains(entry.path) {
                        FilePreview(root: root, path: entry.path)
                            .padding(.leading, 22)
                            .padding(.bottom, AtlasSpace.s)
                    }
                }
            }
            if !excluded.isEmpty {
                Text("Not copied: \(excluded.map(\.path).joined(separator: ", ")). Atlas leaves out repository history and Finder metadata.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        #if DEBUG
        .onAppear { if let path = CodeHighlightSnapshot.expandPath { open.insert(path) } }
        #endif
    }

    private func canPreview(_ entry: PackageEntry) -> Bool { root != nil && entry.kind == .file }

    private func toggle(_ entry: PackageEntry) {
        if open.contains(entry.path) { open.remove(entry.path) } else { open.insert(entry.path) }
    }

    private var summary: String {
        let bytes = files.reduce(Int64(0)) { $0 + $1.size }
        var parts = ["\(files.count) \(files.count == 1 ? "file" : "files")",
                     ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)]
        let hidden = files.count(where: \.isHidden)
        let executable = files.count(where: \.isExecutable)
        let links = files.count { $0.kind == .symlink || $0.kind == .special }
        if hidden > 0 { parts.append("\(hidden) hidden") }
        if executable > 0 { parts.append("\(executable) executable") }
        if links > 0 { parts.append("\(links) \(links == 1 ? "link" : "links")") }
        return parts.joined(separator: " · ")
    }

    private func row(_ entry: PackageEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if canPreview(entry) {
                Button { toggle(entry) } label: {
                    Image(systemName: "chevron.right")
                        .font(AtlasIcon.disclosure)
                        .rotationEffect(.degrees(open.contains(entry.path) ? 90 : 0))
                        .frame(width: 10)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AtlasColor.muted)
                .accessibilityLabel("Contents of \(entry.path)")
                .accessibilityValue(open.contains(entry.path) ? "Expanded" : "Collapsed")
                .accessibilityHint(open.contains(entry.path) ? "Hides the contents" : "Shows the contents")
                .help(open.contains(entry.path) ? "Hide the contents" : "Show the contents")
            }
            Image(systemName: icon(for: entry))
                .foregroundStyle(AtlasColor.muted)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(entry.path)
                .font(AtlasFont.mono)
                .copyable(entry.path)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if canPreview(entry) { toggle(entry) } }
            ForEach(flags(for: entry), id: \.self) { flag in
                Text(flag)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .padding(.horizontal, AtlasSpace.xs)
                    .background(AtlasColor.fill, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
            }
            if entry.kind == .file {
                Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                    .font(AtlasFont.metadata)
                    .foregroundStyle(AtlasColor.muted)
            }
            if let root {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([root.appending(path: entry.path)])
                } label: {
                    Label("Reveal \(entry.path) in Finder", systemImage: "arrow.up.forward")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
            }
        }
        // With controls (the inspector), each stays reachable; without (the import sheet), the row
        // reads as one element.
        .accessibilityElement(children: root == nil ? .combine : .contain)
    }

    private func icon(for entry: PackageEntry) -> String {
        switch entry.kind {
        case .symlink: "link"
        case .special: "exclamationmark.triangle"
        default: entry.isExecutable ? "terminal" : "doc"
        }
    }

    private func flags(for entry: PackageEntry) -> [String] {
        var flags: [String] = []
        if entry.isHidden { flags.append("Hidden") }
        if entry.isExecutable { flags.append("Executable") }
        if entry.kind == .symlink { flags.append("Link → \(entry.linkTarget ?? "?")") }
        if entry.kind == .special { flags.append("Special file") }
        return flags
    }
}
