import AppKit
import AtlasCore
import SwiftUI

/// Findings grouped by check, the notes on what wasn't read, and what static checks can't promise.
struct SecurityReviewSummary: View {
    let review: SecurityReview
    /// Folder to read excerpts from, or nil when the reviewed files are gone (a staged download).
    var excerptFolder: URL?
    var compact = false
    /// Off for a copy only its agent can change, so format findings don't say how to edit it.
    var editable = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if review.findings.isEmpty {
                NoFindingsView(subject: compact ? "this package" : "this copy", listsChecks: !compact)
            } else {
                // The compact form sits under a label that already carries the summary.
                if !compact {
                    HStack(spacing: 8) {
                        SeverityBadge(severity: review.highestSeverity)
                        Text(review.summary).font(AtlasFont.rowTitle)
                    }
                }
                ForEach(FindingCategory.allCases, id: \.self) { category in
                    let findings = review.findings(in: category)
                    if !findings.isEmpty {
                        if compact {
                            Text(category.title).font(AtlasFont.label).foregroundStyle(AtlasColor.muted)
                            ForEach(findings) { FindingRow(finding: $0, folder: excerptFolder) }
                        } else {
                            DetailGroup(title: category.title, icon: category.icon) {
                                ForEach(findings) { FindingRow(finding: $0, folder: excerptFolder, advises: editable || category != .manifest) }
                            }
                        }
                    }
                }
            }
            ForEach(review.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(SecurityReview.limitations).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One finding: severity, title, file and line, explanation and next step. A file reference opens
/// a read-only excerpt when the package folder is known.
struct FindingRow: View {
    let finding: Finding
    let folder: URL?
    /// Leaves out the badge, title and advice, for a row that already shows them.
    var compact = false
    var advises = true
    @State private var excerpt: FileExcerpt?
    @State private var showingExcerpt = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !compact { SeverityBadge(severity: finding.severity) }
            VStack(alignment: .leading, spacing: 3) {
                if !compact {
                    Text(atlasMessage: finding.title).font(AtlasFont.label).fixedSize(horizontal: false, vertical: true)
                }
                if let signer = finding.signer {
                    Label(signer, systemImage: "signature")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
                if let location {
                    if let folder {
                        Button {
                            showingExcerpt.toggle()
                            if showingExcerpt, excerpt == nil, let file = finding.file {
                                Task { excerpt = await FileExcerpt.load(file: file, in: folder, line: finding.line) }
                            }
                        } label: {
                            Label(location, systemImage: showingExcerpt ? "chevron.down" : "chevron.right")
                                .font(AtlasFont.mono)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(AtlasColor.ink)
                        .help(showingExcerpt ? "Hide the lines" : "Show the lines around this finding. Atlas only reads the file.")
                        .accessibilityLabel("\(location), \(showingExcerpt ? "Hide Lines" : "Show Lines")")
                    } else {
                        Text(location).font(AtlasFont.mono).copyable(location)
                    }
                }
                if let evidence = finding.evidence, !showingExcerpt {
                    Text(verbatim: evidence).font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                        .lineLimit(2).copyable(evidence)
                }
                if showingExcerpt, let excerpt { ExcerptView(excerpt: excerpt) }
                Text(atlasMessage: finding.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if !compact, advises, !finding.suggestion.isEmpty {
                    Text(atlasMessage: finding.suggestion).font(AtlasFont.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let folder, let file = finding.file {
                RevealButton(url: folder.appending(path: file))
            }
        }
        .padding(.vertical, 2)
    }

    private var location: String? {
        guard let file = finding.file else { return nil }
        return finding.line.map { "\(file):\($0)" } ?? file
    }
}

private struct ExcerptView: View {
    let excerpt: FileExcerpt

    var body: some View {
        Group {
            switch excerpt {
            case .lines(let lines):
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(lines, id: \.number) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(line.number, format: .number.grouping(.never))
                                .foregroundStyle(AtlasColor.muted)
                                .frame(minWidth: 32, alignment: .trailing)
                            Text(verbatim: line.text).fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 6)
                        .background(line.isTarget ? AtlasColor.selected : .clear, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
                    }
                }
                .font(AtlasFont.metadata)
                .textSelection(.enabled)
            case .unavailable(let reason):
                Text(reason).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
        }
        .padding(AtlasSpace.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: AtlasRadius.control, style: .continuous).strokeBorder(AtlasColor.border))
    }
}

/// A few lines around a finding, read as text from the start of the file. Atlas never runs the file
/// or follows a link out of the package, and spells out invisible characters so they can't hide.
enum FileExcerpt {
    struct Line {
        let number: Int
        let text: String
        let isTarget: Bool
    }

    case lines([Line])
    case unavailable(String)

    static let maxBytes = 512 * 1024
    static let context = 4
    static let maxLineLength = 300

    /// Reads the excerpt away from the main actor: the file can be up to `maxBytes`.
    /// A nonisolated async function runs on the global executor in this language mode.
    nonisolated static func load(file: String, in folder: URL, line: Int?) async -> FileExcerpt {
        read(file: file, in: folder, line: line)
    }

    private static func read(file: String, in folder: URL, line: Int?) -> FileExcerpt {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
        let url = folder.appending(path: file).resolvingSymlinksInPath().standardizedFileURL
        guard url.path.hasPrefix(root + "/") else {
            return .unavailable("This file is outside the skill’s folder, so Atlas doesn’t open it.")
        }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return .unavailable("Atlas can’t read this file.")
        }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: maxBytes)) ?? Data()
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data.dropLast(3), encoding: .utf8) else {
            return .unavailable("This file isn’t UTF-8 text.")
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        let target = max(1, line ?? 1)
        guard target <= lines.count else {
            return .unavailable("Line \(target) is past the first \(maxBytes / 1024) KB, which is all Atlas reads here.")
        }
        let range = max(1, target - context)...min(lines.count, target + context)
        return .lines(range.map { number in
            Line(number: number, text: visible(lines[number - 1]), isTarget: line != nil && number == target)
        })
    }

    /// Spells out characters that change how text reads without being seen, as `⟨U+XXXX⟩`.
    static func visible(_ text: Substring) -> String {
        var output = ""
        var count = 0
        for scalar in text.unicodeScalars {
            guard count < maxLineLength else { output += " [line continues]"; break }
            count += 1
            if scalar == "\t" {
                output += "    "
            } else if scalar.properties.generalCategory == .control || scalar.properties.generalCategory == .format
                        || (0xE0000...0xE007F).contains(scalar.value) {
                output += String(format: "⟨U+%04X⟩", scalar.value)
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }
}

struct RevealButton: View {
    let url: URL

    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            Image(systemName: "folder").frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(AtlasColor.muted)
        .help("Reveal \(abbreviatedPath(url)) in Finder")
        .accessibilityLabel("Reveal in Finder")
    }
}

struct SeverityBadge: View {
    let severity: FindingSeverity?

    var body: some View {
        Image(systemName: severity?.icon ?? "checkmark.circle")
            .foregroundStyle(severity?.color ?? AtlasColor.muted)
            .frame(width: 16)
            .accessibilityLabel(severity?.title ?? "No Findings")
            .help(severity?.title ?? "No findings")
    }
}

/// The honest empty state: names the checks that ran instead of calling anything safe.
struct NoFindingsView: View {
    let subject: String
    var listsChecks = true
    @AppStorage("showHealthChecks") private var showChecks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("No issues found by these checks in \(subject).", systemImage: "checkmark.circle")
                .font(AtlasFont.rowTitle)
            if listsChecks {
                Text("These checks can’t catch everything. Read scripts before an agent runs them.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                // Reference, folded like Health's: the same remembered choice opens both.
                DisclosureGroup("What These \(SecurityCheck.all.count) Checks Cover", isExpanded: $showChecks) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(SecurityCheck.all) { SecurityCheckRow(check: $0) }
                    }
                    .padding(.top, AtlasSpace.s)
                }
                .font(AtlasFont.label)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One security check by name, with what it looks for.
struct SecurityCheckRow: View {
    let check: SecurityCheck

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(check.id.title).font(AtlasFont.label)
            Text(check.summary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

extension FindingSeverity {
    var icon: String {
        switch self {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .critical: "exclamationmark.octagon.fill"
        }
    }

    var color: Color {
        switch self {
        case .info: AtlasColor.muted
        case .warning: AtlasColor.warning
        case .critical: .red
        }
    }

    var pluralTitle: String {
        switch self {
        case .info: "Info"
        case .warning: "Warnings"
        case .critical: "Critical"
        }
    }
}

extension FindingCategory {
    var title: String {
        switch self {
        case .manifest: "SKILL.md Format"
        case .references: "Referenced Files"
        case .package: "Package Contents"
        case .scripts: "Script Patterns"
        case .promptInjection: "Prompt Injection"
        case .permissions: "Requested Permissions"
        case .size: "Size"
        }
    }

    var icon: String {
        switch self {
        case .manifest: "doc.text"
        case .references: "link"
        case .package: "shippingbox"
        case .scripts: "terminal"
        case .promptInjection: "text.bubble"
        case .permissions: "key"
        case .size: "scalemass"
        }
    }
}
