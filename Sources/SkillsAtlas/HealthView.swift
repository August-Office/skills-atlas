import AppKit
import AtlasCore
import SwiftUI

/// Library-wide health: manifests, conflicts, broken links, security findings.
struct HealthView: View {
    let model: LibraryModel
    let openSkill: (String, InspectorTab?, String?) -> Void
    let openUpdates: () -> Void
    @State private var report: HealthReport?
    @State private var checkedAt: Date?
    @State private var error: String?
    @State private var running = false
    @State private var rescanning = false
    @State private var minimum: FindingSeverity = .warning
    @State private var refreshes = 0
    @State private var resolvingSkill: Skill?
    @AppStorage("showHealthChecks") private var showChecks = false
    @Environment(\.atlasReduceMotion) private var reduceMotion

    private struct ReportKey: Equatable {
        let catalogVersion: Int
        let outdatedSkillIDs: Set<String>
        let refreshes: Int
    }

    private var reportKey: ReportKey {
        ReportKey(catalogVersion: model.catalogVersion, outdatedSkillIDs: model.outdatedSkillIDs, refreshes: refreshes)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                }
                if let report {
                    verdict(report)
                    summary(report)
                    findings(report)
                    checksCard
                } else if error == nil {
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
        .task(id: reportKey) { await run() }
        .sheet(item: $resolvingSkill) { skill in
            VersionResolutionSheet(skill: skill, model: model)
        }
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
        if running || rescanning, report != nil { return "Checking again" }
        guard report != nil, let checkedAt else { return "Find skills with missing files, conflicting copies or security warnings." }
        return "Last checked at \(checkedAt.formatted(date: .omitted, time: .shortened))"
    }

    @ViewBuilder
    private var controls: some View {
        Button { Task { await recheck() } } label: {
            Label(running || rescanning ? "Checking" : "Check Again", systemImage: "arrow.clockwise")
        }
        .buttonStyle(AtlasButtonStyle())
        .disabled(running || rescanning || model.loading || !model.hasLoaded)
        .help("Scan the library for file changes and check Health again")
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
        let skills = Dictionary(model.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let levels = FindingSeverity.allCases.reversed().filter { $0 >= minimum }
        let visible = report.items.filter { $0.severity >= minimum }
        ForEach(levels, id: \.self) { severity in
            let items = visible.filter { $0.severity == severity }
            if !items.isEmpty {
                DetailGroup(title: "\(severity.pluralTitle) (\(items.count))", icon: severity.icon) {
                    ForEach(HealthItemKind.allCases, id: \.self) { kind in
                        let group = items.filter { $0.kind == kind }.sorted { $0.title < $1.title }
                        if !group.isEmpty {
                            HealthKindSection(kind: kind, items: group, skills: skills, model: model,
                                              openSkill: openSkill, openUpdates: openUpdates,
                                              resolveVersions: { resolvingSkill = $0 })
                        }
                    }
                }
            }
        }
    }

    private func recheck() async {
        guard !running, !rescanning, !model.loading else { return }
        rescanning = true
        defer { rescanning = false }
        let revision = model.catalogVersion
        await model.reload()
        if model.catalogVersion == revision { refreshes += 1 }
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
        guard !Task.isCancelled, let catalog = model.catalog else { return }
        running = true
        defer { if !Task.isCancelled { running = false } }
        do {
            let result = try await model.library.health(for: catalog, context: HealthContext(outdatedSkillIDs: model.outdatedSkillIDs))
            try Task.checkCancellation()
            report = result
            checkedAt = .now
            error = nil
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

/// Items of one kind, the first few shown and the rest behind Show All.
private struct HealthKindSection: View {
    let kind: HealthItemKind
    let items: [HealthItem]
    let skills: [String: Skill]
    let model: LibraryModel
    let openSkill: (String, InspectorTab?, String?) -> Void
    let openUpdates: () -> Void
    let resolveVersions: (Skill) -> Void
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
                HealthItemRow(item: item, skills: item.skillIDs.compactMap { skills[$0] }, model: model,
                              openSkill: openSkill, openUpdates: openUpdates, resolveVersions: resolveVersions)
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
    let skills: [Skill]
    let model: LibraryModel
    let openSkill: (String, InspectorTab?, String?) -> Void
    let openUpdates: () -> Void
    let resolveVersions: (Skill) -> Void
    @State private var expanded: Bool

    init(item: HealthItem, skills: [Skill], model: LibraryModel,
         openSkill: @escaping (String, InspectorTab?, String?) -> Void, openUpdates: @escaping () -> Void,
         resolveVersions: @escaping (Skill) -> Void) {
        self.item = item
        self.skills = skills
        self.model = model
        self.openSkill = openSkill
        self.openUpdates = openUpdates
        self.resolveVersions = resolveVersions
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
                        Text(atlasMessage: item.suggestion)
                            .font(AtlasFont.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let action = recommendedAction {
                    Button(action.title, action: action.perform)
                        .buttonStyle(AtlasButtonStyle())
                        .fixedSize()
                    if let folder { RevealButton(url: folder) }
                } else if let folder {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        .buttonStyle(AtlasButtonStyle())
                        .fixedSize()
                }
            }
            if hasDetails {
                Group {
                    if reviewsCopies {
                        if expanded { details }
                    } else {
                        DisclosureGroup(isExpanded: $expanded) {
                            details.padding(.top, AtlasSpace.xs)
                        } label: {
                            Text(detailLabel).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        }
                    }
                }
                .padding(.leading, AtlasSpace.xl)
            }
        }
        .padding(.vertical, 6)
    }

    private var details: some View {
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
    }

    private var reviewsCopies: Bool {
        item.kind == .duplicatePackage || item.kind == .nameCollision
    }

    private var affectedLocation: SkillLocation? {
        skills.lazy.flatMap(\.locations).first { item.paths.contains($0.folder.path) }
    }

    private var recommendedAction: (title: String, perform: () -> Void)? {
        switch item.kind {
        case .duplicatePackage, .nameCollision:
            if hasDetails { return (expanded ? "Hide Copies" : "Review Copies", { expanded.toggle() }) }
        case .conflictingVersions:
            if let skill = skills.first {
                let title = skill.versionGroups.count > 1 ? "Resolve Versions" : "Review Copies"
                return (title, { resolveVersions(skill) })
            }
        case .securityFindings:
            if let skill = skills.first, let location = affectedLocation {
                return ("Review Security", { openSkill(skill.id, .security, location.id) })
            }
        case .invalidManifest, .missingMetadata, .missingReferencedFile, .manifestSuggestions:
            if let location = affectedLocation, !location.linked, [.personal, .project].contains(location.scope) {
                return ("Edit Instructions…", { model.edit(location) })
            }
        case .oversizedPackage:
            if let skill = skills.first, let location = affectedLocation {
                return ("Review Files", { openSkill(skill.id, .files, location.id) })
            }
        case .cacheOnly:
            if let folder { return ("Install Copy…", { model.reviewImport(folder: folder) }) }
        case .outdated:
            return ("Open Updates", openUpdates)
        case .brokenLink, .unreadableFolder, .historyProblem, .unsupportedConfiguration:
            break
        }
        return nil
    }

    private var skillLinks: some View {
        let shown = skills.prefix(4)
        return HStack(spacing: 10) {
            ForEach(shown) { skill in
                Button { openSkill(skill.id, nil, nil) } label: {
                    Text(skill.displayName).underline().lineLimit(1)
                }
                    .buttonStyle(.plain)
                    .font(AtlasFont.caption)
                    .help("Open \(skill.displayName) in the library")
            }
            if skills.count > shown.count {
                Text("and \(skills.count - shown.count) more").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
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
        @Environment(\.atlasReduceMotion) private var reduceMotion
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
