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
    @State private var fixRequest: HealthFixRequest?
    @State private var keepingOneCopy: Skill?
    /// Local fixes can run a trial up front. Script pins are only checked for eligibility here.
    @State private var fixableItemIDs: Set<String> = []
    @State private var scriptPins: [String: [HealthScriptPin]] = [:]
    /// The library state `fixableItemIDs` was worked out for. It covers reviewed items too, so
    /// marking an item as reviewed, or showing it again, doesn't repeat the trial runs.
    @State private var fixableFor: FixableKey?
    /// Keep One Copy plans, worked out once per scan rather than on every render.
    @State private var copyPlans = CopyPlans()
    @AppStorage("showHealthChecks") private var showChecks = false
    @AppStorage("showAgentOwnedHealth") private var showAgentOwned = false
    @AppStorage("showReviewedHealth") private var showReviewed = false
    @Environment(\.atlasReduceMotion) private var reduceMotion

    private struct ReportKey: Equatable {
        let catalogVersion: Int
        let outdatedSkillIDs: Set<String>
        let reviewed: Set<String>
        let trustedSources: Set<String>
        let refreshes: Int
    }

    private var reportKey: ReportKey {
        ReportKey(catalogVersion: model.catalogVersion, outdatedSkillIDs: model.outdatedSkillIDs,
                  reviewed: model.reviewedHealthKeys, trustedSources: model.trustedHealthSources, refreshes: refreshes)
    }

    private struct FixableKey: Equatable {
        let catalogVersion: Int
        let refreshes: Int
    }

    private struct CopyPlans {
        var catalogVersion: Int?
        /// Skills whose copies Keep One Copy can sort out.
        var skillIDs: Set<String> = []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                }
                if !model.iCloudConflicts.isEmpty { iCloudConflictCallout }
                if let report {
                    verdict(report)
                    summary(report)
                    findings(report)
                    if !report.agentOwned.isEmpty { agentOwnedCard(report) }
                    if !report.dismissed.isEmpty { reviewedCard(report) }
                    checksCard
                } else if error == nil {
                    AtlasProgress("Checking \(model.skills.count) skills")
                        .frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .frame(maxWidth: AtlasSpace.pageWidth, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .atlasPageEnd()
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        // Re-runs when the library changes. Leaving the screen cancels the task and the run.
        .task(id: reportKey) { await run() }
        .sheet(item: $resolvingSkill) { skill in
            VersionResolutionSheet(skill: skill, model: model)
        }
        .sheet(item: $fixRequest) { request in
            HealthFixSheet(request: request, model: model)
        }
        .sheet(item: $keepingOneCopy) { skill in
            KeepOneCopySheet(skill: skill, model: model)
        }
    }

    /// Skills that changed here and on another Mac. They aren't Health findings (nothing is wrong
    /// with either copy), but sync is held for them until someone chooses, so they're listed first.
    private var iCloudConflictCallout: some View {
        let count = model.iCloudConflicts.count
        return HStack(spacing: AtlasSpace.m) {
            Image(systemName: "exclamationmark.icloud")
                .font(AtlasFont.system(.heading, weight: .medium))
                .foregroundStyle(AtlasColor.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(ICloudConflict.headline(count: count))
                    .font(AtlasFont.section)
                Text(ICloudConflict.explanation(count: count))
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            Spacer(minLength: AtlasSpace.s)
            Button("Resolve…") { model.resolvingICloudConflicts = true }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .fixedSize()
                .disabled(model.presentsSheet)
                .help(ICloudConflict.resolveHelp)
        }
        .padding(AtlasSpace.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .atlasCallout()
        .accessibilityElement(children: .contain)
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
        guard report != nil, let checkedAt else { return "Checking your skills" }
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
            else if warnings > 0 { ("exclamationmark.triangle.fill", AtlasColor.warning, "\(warnings) \(warnings == 1 ? "warning is" : "warnings are") worth a look") }
            else { ("checkmark.circle.fill", .green, "No problems found") }
        // Keeping one copy means choosing a version, so it stays on its own row's button.
        let tidy = model.tidyUpPlan.flatMap { $0.isEmpty ? nil : $0 }
        let tidied = Set(tidy?.fixes.flatMap(\.resolvedItemIDs) ?? [])
        // Tidy Up covers the warnings and the identical copies; this is what it leaves, such as notes.
        let fixable = report.items.filter {
            $0.severity >= minimum && fixableItemIDs.contains($0.id) && copySkill(for: $0) == nil && !tidied.contains($0.id)
        }
        let heading = HStack(spacing: AtlasSpace.m) {
            Image(systemName: icon)
                .font(AtlasFont.system(.heading, weight: .medium))
                .foregroundStyle(colour)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(AtlasFont.section).accessibilityAddTraits(.isHeader)
                Text(tidy.map { "Atlas can sort out: \($0.summary)" }
                     ?? "\(report.packageCount) \(report.packageCount == 1 ? "copy" : "copies") of \(model.skills.count) skills checked")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .help("\(report.packageCount) \(report.packageCount == 1 ? "copy" : "copies") of \(model.skills.count) skills checked")
            }
        }
        let actions = HStack(spacing: AtlasSpace.s) {
            if hidden > 0 {
                Button("Show \(hidden) \(hidden == 1 ? "Note" : "Notes")") { select(.info) }
                    .buttonStyle(AtlasButtonStyle())
                    .help("Include informational findings.")
            }
            if !fixable.isEmpty {
                Button(fixable.count == 1 ? "Fix 1 More…" : "Fix \(fixable.count) More…") {
                    fixRequest = HealthFixRequest(items: fixable)
                }
                .buttonStyle(AtlasButtonStyle(prominent: tidy == nil))
                .help("Preview fixes for the rest of this list")
            }
            if tidy != nil {
                Button("Tidy Up…") { model.tidyingUp = true }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(model.presentsSheet)
                    .help("Choose what to fix and which identical copies to combine. You can undo it.")
            }
        }
        .fixedSize()
        return AtlasCard(fill: AtlasColor.inset) {
            // The actions sit beside the verdict when they fit, and under it when they don't.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AtlasSpace.m) {
                    heading
                    Spacer(minLength: AtlasSpace.s)
                    actions
                }
                VStack(alignment: .leading, spacing: AtlasSpace.m) {
                    heading
                    actions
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
        withAnimation(reduceMotion ? AtlasMotion.reducedSelection : AtlasMotion.selection) { minimum = severity }
    }

    /// Reference, not news: folded until asked for, and the choice is remembered.
    private var checksCard: some View {
        HealthFold(title: "What Atlas Checks", icon: "checklist", trailing: "\(SecurityCheck.all.count) checks", isExpanded: $showChecks) {
            checks
                .padding(.horizontal, AtlasSpace.l)
                .padding(.bottom, AtlasSpace.l)
        }
    }

    private func actions(_ report: HealthReport) -> HealthActions {
        HealthActions(openSkill: openSkill, openUpdates: openUpdates, resolveVersions: { resolvingSkill = $0 },
                      fixable: fixableItemIDs.union(copyItemIDs(in: report)), scriptPins: scriptPins,
                      fix: { item, url in
                          if let skill = copySkill(for: item) {
                              keepingOneCopy = skill
                          } else {
                              let pins = scriptPins[item.id]?.filter { $0.url == url } ?? []
                              fixRequest = HealthFixRequest(items: [item], pins: pins)
                          }
                      },
                      fixAll: { fixRequest = HealthFixRequest(items: $0) })
    }

    /// One card per level. The badge on each problem carries the level, so the card needs no heading.
    @ViewBuilder
    private func findings(_ report: HealthReport) -> some View {
        ForEach(FindingSeverity.allCases.reversed().filter { $0 >= minimum }, id: \.self) { severity in
            let items = report.items.filter { $0.severity == severity }
            if !items.isEmpty {
                AtlasCard { HealthProblemList(items: items, model: model, actions: actions(report)) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(severity.pluralTitle)
            }
        }
    }

    /// Items whose button is Keep One Copy rather than a trial-run fix.
    private func copyItemIDs(in report: HealthReport) -> Set<String> {
        Set(report.items.filter { copySkill(for: $0) != nil }.map(\.id))
    }

    /// The skill whose copies an item is about, when Keep One Copy can sort it out: identical
    /// copies in several folders, or different versions of one skill. Read from the plans worked
    /// out for the current scan.
    private func copySkill(for item: HealthItem) -> Skill? {
        guard [.duplicatePackage, .conflictingVersions].contains(item.kind), item.skillIDs.count == 1,
              copyPlans.skillIDs.contains(item.skillIDs[0]) else { return nil }
        return model.skills.first { $0.id == item.skillIDs[0] }
    }

    /// Works out the Keep One Copy plans once for each scan, for the skills the report lists as
    /// having several copies.
    private func updateCopyPlans(for report: HealthReport, catalogVersion: Int) {
        guard copyPlans.catalogVersion != catalogVersion else { return }
        let listed = Set((report.items + report.dismissed)
            .filter { [.duplicatePackage, .conflictingVersions].contains($0.kind) && $0.skillIDs.count == 1 }
            .map { $0.skillIDs[0] })
        let ids = model.skills.filter { listed.contains($0.id) && $0.keepOneCopyPlan() != nil }.map(\.id)
        copyPlans = CopyPlans(catalogVersion: catalogVersion, skillIDs: Set(ids))
    }

    /// Checks local fix availability off the main thread. Pins defer their download and trial.
    private static func fixOptions(in items: [HealthItem], catalog: Catalog, library: Library) async
    -> (local: Set<String>, pins: [String: [HealthScriptPin]]) {
        await Task.detached(priority: .utility) {
            let local = Set(library.healthFixes(for: items, catalog: catalog).flatMap(\.improvedItemIDs))
            return (local, Dictionary(grouping: library.healthScriptPins(for: items, catalog: catalog), by: \.itemID))
        }.value
    }

    /// Skills an agent built in or syncs: worth knowing, but only their agent can change them.
    private func agentOwnedCard(_ report: HealthReport) -> some View {
        HealthFold(title: "From Your Agents", icon: "shippingbox", trailing: "\(report.agentOwned.count)", isExpanded: $showAgentOwned) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Built into an agent or synced by it, so only the agent can change them. Critical findings are listed above instead.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, AtlasSpace.l)
                HealthProblemList(items: report.agentOwned, model: model,
                                  actions: HealthActions(openSkill: openSkill, openUpdates: openUpdates, resolveVersions: { _ in }))
            }
        }
    }

    private func reviewedCard(_ report: HealthReport) -> some View {
        let skills = Dictionary(model.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return HealthFold(title: "Reviewed", icon: "checkmark.seal", trailing: "\(report.dismissed.count)", isExpanded: $showReviewed) {
            VStack(alignment: .leading, spacing: 0) {
                Text("These come back if the skill changes.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .infoTip("Manage trusted sources in Settings → Privacy & Security.")
                    .padding(.bottom, AtlasSpace.s)
                ForEach(report.dismissed) { item in
                    let names = item.skillIDs.compactMap { skills[$0]?.displayName }
                    HStack(spacing: AtlasSpace.s) {
                        SeverityBadge(severity: item.severity)
                        Text(names.isEmpty ? item.title : names.prefix(3).joined(separator: ", ")).font(AtlasFont.label).lineLimit(1)
                        Text(atlasMessage: item.trustedSource.map { "Trusted source · \($0)" } ?? (names.isEmpty ? "" : item.title))
                            .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(1)
                        Spacer(minLength: AtlasSpace.s)
                        if item.trustedSource == nil {
                            Button("Show Again") { model.setHealthItems([item], reviewed: false) }
                                .buttonStyle(AtlasRowButtonStyle())
                                .font(AtlasFont.label)
                                .fixedSize()
                                .help("Move this back to the list of problems")
                        }
                    }
                    .frame(minHeight: 38)
                    .help(item.explanation)
                }
            }
            .padding(.horizontal, AtlasSpace.l)
            .padding(.bottom, AtlasSpace.l)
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 16, alignment: .topLeading)], alignment: .leading, spacing: 10) {
                ForEach(SecurityCheck.all) { SecurityCheckRow(check: $0) }
            }
            Text(SecurityReview.limitations).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func run() async {
        guard !Task.isCancelled, let catalog = model.catalog else { return }
        running = true
        defer { if !Task.isCancelled { running = false } }
        let fixKey = FixableKey(catalogVersion: model.catalogVersion, refreshes: refreshes)
        do {
            let result = try await model.library.health(for: catalog, context: model.healthContext)
            try Task.checkCancellation()
            report = result
            checkedAt = .now
            error = nil
            updateCopyPlans(for: result, catalogVersion: fixKey.catalogVersion)
            guard fixableFor != fixKey else { return }
            let options = await Self.fixOptions(in: result.items + result.dismissed, catalog: catalog, library: model.library)
            // The trials don't stop when this check is cancelled, so a newer check may already have
            // replaced the report; its own trials set the buttons.
            guard !Task.isCancelled, model.catalogVersion == fixKey.catalogVersion else { return }
            fixableItemIDs = options.local
            scriptPins = options.pins
            fixableFor = fixKey
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled {
                self.error = error.localizedDescription
                fixableItemIDs = []
                scriptPins = [:]
                fixableFor = nil
            }
        }
    }
}

/// Security findings for one copy, shown in the inspector.
struct SkillSecurityView: View {
    let model: LibraryModel
    let location: SkillLocation
    @State private var review: Result<SecurityReview, Error>?
    @State private var sourceToTrust: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(abbreviatedPath(location.folder))
                .font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
                .lineLimit(1).truncationMode(.middle)
                .help("The copy Atlas checked")
            if let source = location.provenance {
                if model.trustedHealthSources.contains(source) {
                    Label("Trusted source · \(source)", systemImage: "checkmark.shield")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                } else {
                    Button("Trust \(source)…") { sourceToTrust = source }
                        .buttonStyle(AtlasButtonStyle())
                }
            }
            FindingDecision(model: model, location: location)
            switch review {
            case .success(let review):
                SecurityReviewSummary(review: review, excerptFolder: location.folder, editable: location.canBeFixedByAtlas || location.linked)
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasColor.muted)
            case nil:
                AtlasProgress("Checking this copy")
            }
        }
        .confirmHealthSourceTrust($sourceToTrust, model: model)
        .task(id: location.id + (location.fingerprint ?? "")) {
            review = nil
            let result: Result<SecurityReview, Error>
            do { result = .success(try await model.library.securityReview(folder: location.folder)) } catch { result = .failure(error) }
            if !Task.isCancelled { review = result }
        }
    }
}

extension View {
    func confirmHealthSourceTrust(_ source: Binding<String?>, model: LibraryModel) -> some View {
        alert("Trust This Source?", isPresented: Binding(
            get: { source.wrappedValue != nil },
            set: { if !$0 { source.wrappedValue = nil } }
        ), presenting: source.wrappedValue) { name in
            Button("Trust Source") { model.setHealthSource(name, trusted: true) }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text("Warnings and notes from \(name) move to Reviewed, including after updates. Critical findings still appear. You can remove trust in Settings → Privacy & Security.")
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
                .atlasPressScale(configuration.isPressed, to: 0.98)
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}
