import AppKit
import AtlasCore
import SwiftUI

/// Lists every file Atlas would copy, flags what deserves a second look, and names what it leaves out.
struct PackageFileList: View {
    let entries: [PackageEntry]
    var excluded: [PackageEntry] = []
    /// When set, rows offer Reveal in Finder.
    var root: URL?

    private var files: [PackageEntry] { entries.filter { $0.kind != .directory } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            LazyVStack(alignment: .leading, spacing: AtlasSpace.xs) {
                ForEach(files) { entry in row(entry) }
            }
            if !excluded.isEmpty {
                Text("Not copied: \(excluded.map(\.path).joined(separator: ", ")). Atlas leaves out repository history and Finder metadata.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
            Image(systemName: icon(for: entry))
                .foregroundStyle(AtlasColor.muted)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(entry.path)
                .font(AtlasFont.mono)
                .copyable(entry.path)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(flags(for: entry), id: \.self) { flag in
                Text(flag)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .padding(.horizontal, AtlasSpace.xs)
                    .background(AtlasColor.fill, in: RoundedRectangle(cornerRadius: 4))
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
        .accessibilityElement(children: .combine)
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
