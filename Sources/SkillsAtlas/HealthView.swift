import AppKit
import AtlasCore
import SwiftUI

/// Library-wide health: manifests, conflicts, broken links, security findings.
struct HealthView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void
    @State private var report: HealthReport?
    @State private var checkedAt: Date?
    @State private var error: String?
    @State private var running = false
    @State private var minimum: FindingSeverity = .warning
    @State private var refreshes = 0
    @AppStorage("showHealthChecks") private var showChecks = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Changes whenever a scan produces different skills or different package contents.
    private var libraryKey: Int {
        var hasher = Hasher()
        for skill in model.skills {
            hasher.combine(skill.id)
            for location in skill.locations { hasher.combine(location.id); hasher.combine(location.fingerprint) }
        }
        model.issues.forEach { hasher.combine($0.id) }
        model.outdatedSkillIDs.sorted().forEach { hasher.combine($0) }
        hasher.combine(refreshes)
        return hasher.finalize()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let report {
                    verdict(report)
                    summary(report)
                    findings(report)
                    checksCard
                } else if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                } else {
                    AtlasProgress("Checking \(model.skills.count) skills")
                        .frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        // Re-runs when the library changes. Leaving the screen cancels the task and the run.
        .task(id: libraryKey) { await run() }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                heading
                Spacer()
                controls
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                HStack { controls }
            }
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Health").atlasTitle().accessibilityAddTraits(.isHeader)
            Text(subtitle).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
        }
    }

    private var subtitle: String {
        if running, report != nil { return "Checking again" }
        guard report != nil, let checkedAt else { return "Find skills with missing files, conflicting copies or security warnings." }
        return "Last checked at \(checkedAt.formatted(date: .omitted, time: .shortened))"
    }

    @ViewBuilder
    private var controls: some View {
        Button { refreshes += 1 } label: {
            Label(running ? "Checking" : "Check Again", systemImage: "arrow.clockwise")
        }
        .buttonStyle(AtlasButtonStyle())
        .disabled(running || !model.hasLoaded)
        .help("Read every package again. Unchanged packages come from the cache.")
    }

    /// The answer first: is the library healthy, and if not, how bad is it.
    private func verdict(_ report: HealthReport) -> some View {
        let counts = report.countsBySeverity
        let critical = counts[.critical] ?? 0, warnings = counts[.warning] ?? 0
        let hidden = report.items.filter { $0.severity < minimum }.count
        let (icon, colour, title): (String, Color, String) =
            if critical > 0 { ("exclamationmark.octagon.fill", .red, "\(critical) critical \(critical == 1 ? "problem needs" : "problems need") attention") }
            else if warnings > 0 { ("exclamationmark.triangle.fill", .orange, "\(warnings) \(warnings == 1 ? "warning is" : "warnings are") worth a look") }
            else { ("checkmark.circle.fill", .green, "No problems found") }
        return AtlasCard(fill: AtlasColor.inset) {
            HStack(spacing: AtlasSpace.m) {
                Image(systemName: icon)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(colour)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(AtlasFont.section).accessibilityAddTraits(.isHeader)
                    Text("\(report.packageCount) \(report.packageCount == 1 ? "copy" : "copies") of \(model.skills.count) skills checked")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                }
                Spacer(minLength: AtlasSpace.s)
                if hidden > 0 {
                    Button("Show \(hidden) \(hidden == 1 ? "Note" : "Notes")") { select(.info) }
                        .buttonStyle(AtlasButtonStyle())
                        .help("List the lower-severity items too")
                }
            }
            .padding(AtlasSpace.l)
        }
        .accessibilityElement(children: .contain)
    }

    /// One tile per level. The tiles are the filter: choosing one lists that level and everything
    /// more severe, and the listed levels stay lit while the rest fade.
    private func summary(_ report: HealthReport) -> some View {
        let counts = report.countsBySeverity
        return HStack(spacing: AtlasSpace.s) {
            ForEach(FindingSeverity.allCases.reversed(), id: \.self) { severity in
                let count = counts[severity] ?? 0
                let listed = severity >= minimum
                Button { select(severity) } label: {
                    AtlasStatTile(value: count, quiet: count == 0) {
                        HStack(spacing: 5) {
                            Image(systemName: severity.icon).foregroundStyle(severity.color).accessibilityHidden(true)
                            Text(severity.pluralTitle)
                        }
                    }
                }
                .buttonStyle(SeverityTileStyle(listed: listed))
                .help(Self.filterHelp(severity))
                .accessibilityLabel("\(severity.pluralTitle), \(count)")
                .accessibilityValue(listed ? "Listed" : "Hidden")
                .accessibilityHint(Self.filterHelp(severity))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private static func filterHelp(_ severity: FindingSeverity) -> String {
        switch severity {
        case .critical: "List critical problems only"
        case .warning: "List warnings and critical problems"
        case .info: "List everything, including notes"
        }
    }

    private func select(_ severity: FindingSeverity) {
        withAnimation(AtlasMotion.selection) { minimum = severity }
    }

    /// Reference, not news: folded until asked for, and the choice is remembered.
    private var checksCard: some View {
        AtlasCard {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { showChecks.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checklist").frame(width: 16).foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
                        Text("What Atlas Checks").font(AtlasFont.section)
                        Spacer()
                        Text("\(SecurityCheck.all.count) checks").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        Image(systemName: "chevron.right")
                            .font(AtlasIcon.disclosure)
                            .foregroundStyle(AtlasColor.muted)
                            .rotationEffect(.degrees(showChecks ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                    .padding(AtlasSpace.l)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                .accessibilityValue(showChecks ? "Expanded" : "Collapsed")
                if showChecks {
                    checks
                        .padding(.horizontal, AtlasSpace.l)
                        .padding(.bottom, AtlasSpace.l)
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private func findings(_ report: HealthReport) -> some View {
        let names = Dictionary(model.skills.map { ($0.id, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        let levels = FindingSeverity.allCases.reversed().filter { $0 >= minimum }
        let visible = report.items.filter { $0.severity >= minimum }
        ForEach(levels, id: \.self) { severity in
            let items = visible.filter { $0.severity == severity }
            if !items.isEmpty {
                DetailGroup(title: "\(severity.pluralTitle) (\(items.count))", icon: severity.icon) {
                    ForEach(HealthItemKind.allCases, id: \.self) { kind in
                        let group = items.filter { $0.kind == kind }.sorted { $0.title < $1.title }
                        if !group.isEmpty {
                            HealthKindSection(kind: kind, items: group, names: names, openSkill: openSkill)
                        }
                    }
                }
            }
        }
    }

    private var checks: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Every copy is checked against these rules, plus version conflicts, duplicates, broken links, name collisions and scan problems.")
                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 10) {
                ForEach(SecurityCheck.all) { check in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(check.id.title).font(AtlasFont.label)
                        Text(check.summary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(SecurityReview.limitations).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func run() async {
        guard let catalog = model.catalog else { return }
        running = true
        defer { running = false }
        do {
            let result = try await model.library.health(for: catalog, context: HealthContext(outdatedSkillIDs: model.outdatedSkillIDs))
            try Task.checkCancellation()
            report = result
            checkedAt = .now
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Items of one kind, the first few shown and the rest behind Show All.
private struct HealthKindSection: View {
    let kind: HealthItemKind
    let items: [HealthItem]
    let names: [String: String]
    let openSkill: (String) -> Void
    @State private var showingAll = false
    private static let limit = 12

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: kind.icon).frame(width: 16).accessibilityHidden(true)
                Text(kind.title)
                Text(items.count, format: .number).monospacedDigit()
            }
            .font(AtlasFont.label)
            .foregroundStyle(AtlasColor.muted)
            .padding(.top, AtlasSpace.xs)
            ForEach(showingAll ? items : Array(items.prefix(Self.limit))) { item in
                HealthItemRow(item: item, names: names, openSkill: openSkill)
                if item.id != items.last?.id { AtlasDivider() }
            }
            if items.count > Self.limit {
                Button(showingAll ? "Show Fewer" : "Show All \(items.count)") { showingAll.toggle() }
                    .buttonStyle(AtlasButtonStyle())
            }
        }
    }
}

private struct HealthItemRow: View {
    let item: HealthItem
    let names: [String: String]
    let openSkill: (String) -> Void
    @State private var expanded: Bool

    init(item: HealthItem, names: [String: String], openSkill: @escaping (String) -> Void) {
        self.item = item
        self.names = names
        self.openSkill = openSkill
        _expanded = State(initialValue: item.severity == .critical)
    }

    private var folder: URL? { item.paths.first.map { URL(fileURLWithPath: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                SeverityBadge(severity: item.severity)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(AtlasFont.rowTitle).fixedSize(horizontal: false, vertical: true)
                    if !item.skillIDs.isEmpty { skillLinks }
                    Text(atlasMessage: item.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if !item.suggestion.isEmpty {
                        Text(atlasMessage: item.suggestion).font(AtlasFont.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let folder { RevealButton(url: folder) }
            }
            if hasDetails {
                DisclosureGroup(isExpanded: $expanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(item.findings) { FindingRow(finding: $0, folder: folder) }
                        if item.paths.count > 1 {
                            ForEach(item.paths, id: \.self) { path in
                                HStack {
                                    Text((path as NSString).abbreviatingWithTildeInPath)
                                        .font(AtlasFont.mono).copyable(path)
                                        .lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    RevealButton(url: URL(fileURLWithPath: path))
                                }
                            }
                        }
                    }
                    .padding(.top, AtlasSpace.xs)
                } label: {
                    Text(detailLabel).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
                .padding(.leading, AtlasSpace.xl)
            }
        }
        .padding(.vertical, 6)
    }

    private var skillLinks: some View {
        let shown = item.skillIDs.prefix(4)
        return HStack(spacing: 10) {
            ForEach(shown, id: \.self) { id in
                Button { openSkill(id) } label: {
                    Text(names[id] ?? id).underline().lineLimit(1)
                }
                    .buttonStyle(.plain)
                    .font(AtlasFont.caption)
                    .help("Open \(names[id] ?? id) in the library")
            }
            if item.skillIDs.count > shown.count {
                Text("and \(item.skillIDs.count - shown.count) more").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
        }
    }

    private var hasDetails: Bool { !item.findings.isEmpty || item.paths.count > 1 }

    private var detailLabel: String {
        var parts: [String] = []
        if !item.findings.isEmpty { parts.append("\(item.findings.count) \(item.findings.count == 1 ? "Finding" : "Findings")") }
        if item.paths.count > 1 { parts.append("\(item.paths.count) Folders") }
        return parts.joined(separator: ", ")
    }
}

/// Security findings for one copy, shown in the inspector.
struct SkillSecurityView: View {
    let model: LibraryModel
    let location: SkillLocation
    @State private var review: Result<SecurityReview, Error>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text((location.folder.path as NSString).abbreviatingWithTildeInPath)
                .font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                .lineLimit(1).truncationMode(.middle)
                .help("The copy Atlas checked")
            switch review {
            case .success(let review):
                SecurityReviewSummary(review: review, excerptFolder: location.folder)
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.muted)
            case nil:
                AtlasProgress("Checking this copy")
            }
        }
        .task(id: location.id + (location.fingerprint ?? "")) {
            review = nil
            let result: Result<SecurityReview, Error>
            do { result = .success(try await model.library.securityReview(folder: location.folder)) } catch { result = .failure(error) }
            if !Task.isCancelled { review = result }
        }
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
        case .unsupportedConfiguration: "Unsupported Setup"
        case .outdated: "Updates Available"
        case .securityFindings: "Security Findings"
        }
    }

    var icon: String {
        switch self {
        case .securityFindings: "lock.shield"
        case .conflictingVersions, .duplicatePackage, .nameCollision: "square.on.square"
        case .brokenLink: "link"
        case .outdated: "arrow.down.circle"
        case .invalidManifest, .manifestSuggestions, .missingMetadata: "doc.text"
        case .missingReferencedFile: "doc.questionmark"
        case .oversizedPackage: "scalemass"
        case .cacheOnly: "shippingbox"
        default: "exclamationmark.triangle"
        }
    }
}

/// A severity tile as a filter button: listed levels stay lit, hidden ones fade; hover lifts the fill.
private struct SeverityTileStyle: ButtonStyle {
    let listed: Bool

    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration, listed: listed)
    }

    private struct Tile: View {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isFocused) private var focused
        @State private var hovered = false
        let configuration: Configuration
        let listed: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: AtlasRadius.tile, style: .continuous)
            configuration.label
                .opacity(listed ? 1 : 0.45)
                .overlay(shape.strokeBorder(focused ? AtlasColor.focus : (hovered ? AtlasColor.border : .clear)))
                .animation(AtlasMotion.hover(hovered), value: hovered)
                .animation(reduceMotion ? nil : AtlasMotion.press) { $0.scaleEffect(configuration.isPressed ? 0.98 : 1) }
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}
