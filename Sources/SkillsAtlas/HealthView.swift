import AppKit
import AtlasCore
import SwiftUI

/// Library-wide health: manifests, conflicts, broken links, security findings.
struct HealthView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void
    @State private var report: HealthReport?
    @State private var error: String?
    @State private var running = false
    @State private var minimum: FindingSeverity = .warning

    private var visibleItems: [HealthItem] {
        (report?.items ?? []).filter { $0.severity >= minimum }
            .sorted {
                guard $0.severity == $1.severity else { return $0.severity > $1.severity }
                return $0.title == $1.title ? ($0.skillIDs.first ?? "") < ($1.skillIDs.first ?? "") : $0.title < $1.title
            }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let report {
                    summary(report)
                    if report.items.isEmpty {
                        NoFindingsView(subject: "your library")
                    } else if visibleItems.isEmpty {
                        ContentUnavailableView {
                            Label("No issues at this level", systemImage: "line.3.horizontal.decrease.circle")
                        } actions: {
                            Button("Show All Results") { minimum = .info }
                        }
                    } else {
                        ForEach(HealthItemKind.allCases, id: \.self) { kind in
                            let items = visibleItems.filter { $0.kind == kind }
                            if !items.isEmpty {
                                DetailGroup(title: kind.title, icon: kind.icon) {
                                    ForEach(items) { item in HealthItemRow(item: item, model: model, openSkill: openSkill) }
                                }
                            }
                        }
                    }
                    Text(SecurityReview.limitations)
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView("Checking \(model.skills.count) skills…")
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        // Re-run whenever a scan produces a new catalog. Leaving the screen cancels the run.
        .task(id: model.skills.map(\.id).joined(separator: "|") + "\(model.skills.flatMap(\.locations).compactMap(\.fingerprint).hashValue)" + model.outdatedSkillIDs.sorted().joined(separator: ",")) {
            await run()
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Health").atlasTitle().accessibilityAddTraits(.isHeader)
                Text("Find skills with missing files, conflicting copies or security warnings.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            Spacer()
            AtlasSegmentedControl(
                title: "Show",
                options: [FindingSeverity.critical, .warning, .info],
                selection: $minimum
            ) { severity in
                switch severity {
                case .critical: "Critical"
                case .warning: "Warnings & Critical"
                default: "Everything"
                }
            }
            Button { Task { await run() } } label: {
                Label(running ? "Checking…" : "Check Again", systemImage: "arrow.clockwise")
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(running || model.catalog == nil)
        }
    }

    private func summary(_ report: HealthReport) -> some View {
        let counts = report.countsBySeverity
        return HStack(spacing: 0) {
            ForEach(FindingSeverity.allCases.reversed(), id: \.self) { severity in
                VStack(alignment: .leading, spacing: 4) {
                    Label(severity.title, systemImage: severity.icon).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    Text(counts[severity] ?? 0, format: .number).atlasHeading().monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AtlasSpace.l)
                .accessibilityElement(children: .combine)
                if severity != .info { Divider() }
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("Copies Checked").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                Text(report.packageCount, format: .number).atlasHeading().monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AtlasSpace.l)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(AtlasColor.border))
    }

    private func run() async {
        guard let catalog = model.catalog else { return }
        running = true
        defer { running = false }
        do {
            let result = try await model.library.health(for: catalog, context: HealthContext(outdatedSkillIDs: model.outdatedSkillIDs))
            guard !Task.isCancelled else { return }
            report = result
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct HealthItemRow: View {
    let item: HealthItem
    let model: LibraryModel
    let openSkill: (String) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SeverityBadge(severity: item.severity)
                VStack(alignment: .leading, spacing: 3) {
                    // Lead with the skill: several rows of the same kind share a title, so the
                    // title alone doesn't say which skill needs attention.
                    if let subject, let id = item.skillIDs.first {
                        // The name is the way in: one action per row instead of a button and an icon.
                        Button { openSkill(id) } label: {
                            HStack(spacing: 4) {
                                Text(subject)
                                Image(systemName: "chevron.right")
                                    .font(AtlasIcon.disclosure)
                                    .foregroundStyle(AtlasColor.muted)
                                    .accessibilityHidden(true)
                            }
                            .font(AtlasFont.rowTitle)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Show \(subject) in the library")
                        // Regular, under the medium skill name: two stacked medium lines read as one blur.
                        Text(item.title).font(AtlasFont.body).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(item.title).font(AtlasFont.rowTitle).fixedSize(horizontal: false, vertical: true)
                    }
                    Text(item.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.suggestion.isEmpty {
                        Text(item.suggestion).font(AtlasFont.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if subject == nil, let id = item.skillIDs.first {
                    Button("Show Skill") { openSkill(id) }.buttonStyle(AtlasButtonStyle())
                }
                if let path = item.paths.first {
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                    } label: { Label("Reveal in Finder", systemImage: "arrow.up.forward").labelStyle(.iconOnly) }
                    .buttonStyle(.borderless)
                    .help("Reveal \((path as NSString).abbreviatingWithTildeInPath) in Finder")
                }
            }
            if !item.findings.isEmpty || item.paths.count > 1 || item.skillIDs.count > 1 {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(item.findings) { FindingRow(finding: $0, folder: item.paths.first.map(URL.init(fileURLWithPath:))) }
                        ForEach(item.paths.dropFirst(), id: \.self) { path in
                            Text((path as NSString).abbreviatingWithTildeInPath).font(AtlasFont.mono).textSelection(.enabled)
                        }
                        if item.skillIDs.count > 1 {
                            Text("Skills: " + item.skillIDs.joined(separator: ", ")).font(AtlasFont.caption)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    Text(detailLabel).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var subject: String? {
        let names = item.skillIDs.compactMap { id in model.skills.first { $0.id == id }?.displayName }
        guard let first = names.first else { return nil }
        return names.count == 1 ? first : "\(first) and \(names.count - 1) more"
    }

    private var detailLabel: String {
        item.findings.isEmpty ? "Details" : "\(item.findings.count) \(item.findings.count == 1 ? "finding" : "findings")"
    }
}

/// Security findings for one copy, shown in the inspector.
struct SkillSecurityView: View {
    let model: LibraryModel
    let location: SkillLocation
    @State private var review: Result<SecurityReview, Error>?

    var body: some View {
        Group {
            switch review {
            case .success(let review):
                SecurityReviewSummary(review: review)
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.muted)
            case nil:
                ProgressView("Checking this copy…").controlSize(.small)
            }
        }
        .task(id: location.id + (location.fingerprint ?? "")) {
            review = nil
            let folder = location.folder
            let result: Result<SecurityReview, Error>
            do { result = .success(try await model.library.securityReview(folder: folder)) } catch { result = .failure(error) }
            if !Task.isCancelled { review = result }
        }
    }
}

/// Findings grouped by category, the checks that ran, and what static checks can't promise.
struct SecurityReviewSummary: View {
    let review: SecurityReview
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !review.findings.isEmpty {
                HStack(spacing: 8) {
                    SeverityBadge(severity: review.highestSeverity)
                    Text(review.summary).font(AtlasFont.rowTitle)
                }
            }
            if review.findings.isEmpty {
                NoFindingsView(subject: "this copy", compact: compact)
            } else {
                ForEach(FindingCategory.allCases, id: \.self) { category in
                    let findings = review.findings(in: category).sorted { $0.severity > $1.severity }
                    if !findings.isEmpty {
                        DetailGroup(title: category.title) {
                            ForEach(findings) { FindingRow(finding: $0, folder: review.folder) }
                        }
                    }
                }
            }
            ForEach(review.notes, id: \.self) { note in
                Label(note, systemImage: "info.circle").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            if !compact {
                Text(SecurityReview.limitations).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FindingRow: View {
    let finding: Finding
    let folder: URL?
    @State private var excerpt: String?
    @State private var showingExcerpt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SeverityBadge(severity: finding.severity)
                VStack(alignment: .leading, spacing: 2) {
                    Text(finding.title).font(AtlasFont.label).fixedSize(horizontal: false, vertical: true)
                    if let file = finding.file {
                        Button {
                            showingExcerpt.toggle()
                            if showingExcerpt, excerpt == nil, let folder {
                                excerpt = Self.excerpt(folder.appending(path: file), line: finding.line)
                            }
                        } label: {
                            Text(finding.line.map { "\(file):\($0)" } ?? file).font(AtlasFont.mono)
                        }
                        .buttonStyle(.link)
                        .help("Show the lines around this finding")
                    }
                    Text(finding.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if !finding.suggestion.isEmpty {
                        Text(finding.suggestion).font(AtlasFont.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if showingExcerpt, let excerpt {
                Text(verbatim: excerpt)
                    .font(AtlasFont.mono)
                    .textSelection(.enabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AtlasColor.inset, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Up to three lines either side of `line`, read from at most 256 KB of the file. Never executed.
    static func excerpt(_ url: URL, line: Int?) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "Atlas can’t read this file." }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
        guard let text = String(data: data, encoding: .utf8) else { return "This file isn’t text." }
        let lines = text.components(separatedBy: "\n")
        let center = max(1, line ?? 1)
        let range = max(1, center - 3)...min(lines.count, center + 3)
        guard !range.isEmpty, range.lowerBound <= lines.count else { return "" }
        return range.map { number in
            let marker = number == center ? "›" : " "
            let content = lines[number - 1]
            return "\(marker) \(String(format: "%4d", number))  \(content.prefix(240))"
        }.joined(separator: "\n")
    }
}

struct SeverityBadge: View {
    let severity: FindingSeverity?

    var body: some View {
        Image(systemName: severity?.icon ?? "checkmark.circle")
            .foregroundStyle(severity == .critical ? Color.red : (severity == .warning ? Color.orange : AtlasColor.muted))
            .accessibilityLabel(severity?.title ?? "No findings")
            .frame(width: 16)
    }
}

/// Honest empty state: names the checks that ran instead of claiming anything is safe.
struct NoFindingsView: View {
    let subject: String
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("No issues found by these checks in \(subject).", systemImage: "checkmark.circle")
                .font(AtlasFont.rowTitle)
            if !compact {
                ForEach(SecurityCheck.all) { check in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(check.title).font(AtlasFont.label)
                        Text(check.summary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

extension FindingSeverity {
    var icon: String {
        switch self {
        case .info: "info.circle"
        case .warning: "exclamationmark.triangle"
        case .critical: "exclamationmark.octagon"
        }
    }
}

extension FindingCategory {
    var title: String {
        rawValue.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).capitalized
    }
}

extension HealthItemKind {
    var title: String {
        switch self {
        case .duplicatePackage: "Identical Copies"
        case .conflictingVersions: "Conflicting Versions"
        case .brokenLink: "Broken Links"
        case .invalidManifest: "Skill Files That Need Fixing"
        case .unreadableFolder: "Unreadable Folders"
        case .oversizedPackage: "Large Skills"
        case .historyProblem: "Atlas History"
        case .missingMetadata: "Missing Skill Details"
        case .missingReferencedFile: "Missing Referenced Files"
        case .manifestSuggestions: "Suggested Skill File Edits"
        case .nameCollision: "Skills With the Same Name"
        case .cacheOnly: "Only in Plugin Cache"
        case .unsupportedConfiguration: "Unsupported Configurations"
        case .outdated: "Outdated"
        case .securityFindings: "Security Findings"
        }
    }

    var icon: String {
        switch self {
        case .securityFindings: "lock.shield"
        case .conflictingVersions, .duplicatePackage, .nameCollision: "square.on.square"
        case .brokenLink: "link"
        case .outdated: "arrow.down.circle"
        default: "exclamationmark.triangle"
        }
    }
}
