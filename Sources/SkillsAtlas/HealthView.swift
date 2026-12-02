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
            else if warnings > 0 { ("exclamationmark.triangle.fill", .orange, "\(warnings) \(warnings == 1 ? "warning is" : "warnings are") worth a look") }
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
        AtlasCard {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : AtlasMotion.disclosure) { showChecks.toggle() }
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
                                              resolveVersions: { resolvingSkill = $0 },
                                              fixable: fixableItemIDs.union(copyItemIDs(in: report)),
                                              scriptPins: scriptPins,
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
                    }
                }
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
        let skills = Dictionary(model.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return AtlasCard {
            DisclosureGroup(isExpanded: $showAgentOwned) {
                VStack(alignment: .leading, spacing: AtlasSpace.s) {
                    Text("Built into an agent or synced by it, so only the agent can change them. Critical findings are listed above instead.")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(report.agentOwned) { agentOwnedRow($0, skills: skills) }
                }
                .padding(.top, AtlasSpace.s)
            } label: {
                // No ⓘ here: a click on it would open the section instead.
                Text("From Your Agents (\(report.agentOwned.count))").font(AtlasFont.section)
            }
            .padding(AtlasSpace.l)
        }
    }

    private func agentOwnedRow(_ item: HealthItem, skills: [String: Skill]) -> some View {
        let names = item.skillIDs.compactMap { skills[$0]?.displayName }.joined(separator: ", ")
        let subject = names.isEmpty ? item.title : names
        return HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
            HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
                SeverityBadge(severity: item.severity)
                Text(atlasMessage: subject).font(AtlasFont.label)
                if !names.isEmpty {
                    Text(atlasMessage: item.title).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
            .help(item.explanation)
            // The text reads as one; the buttons stay buttons.
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let skill = item.skillIDs.compactMap({ skills[$0] }).first,
               let location = skill.locations.first(where: { item.paths.contains($0.folder.path) }) {
                Button("Review") { openSkill(skill.id, .security, location.id) }
                    .buttonStyle(AtlasButtonStyle())
                    .accessibilityLabel("Review \(subject)")
            }
            Button("Looks OK") { model.setHealthItems([item], reviewed: true) }
                .buttonStyle(AtlasButtonStyle())
                .help("Hide this until the skill changes")
                .accessibilityLabel("\(subject) looks OK")
        }
    }

    private func reviewedCard(_ report: HealthReport) -> some View {
        let skills = Dictionary(model.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return DetailGroup(title: "Reviewed (\(report.dismissed.count))", icon: "checkmark.seal") {
            VStack(alignment: .leading, spacing: 4) {
                Text("These come back if the skill changes.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .infoTip("Manage trusted sources in Settings → Privacy & Security.")
                ForEach(report.dismissed) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        SeverityBadge(severity: item.severity)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(atlasMessage: item.title).font(AtlasFont.rowTitle)
                            let names = item.skillIDs.compactMap { skills[$0]?.displayName }
                            if !names.isEmpty {
                                Text(names.prefix(3).joined(separator: ", ")).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            }
                            if let source = item.trustedSource {
                                Text("Trusted source · \(source)").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                DisclosureGroup("Show Findings") {
                                    ForEach(item.findings) { FindingRow(finding: $0, folder: nil) }
                                }
                                .font(AtlasFont.caption)
                            }
                        }
                        Spacer(minLength: AtlasSpace.s)
                        if item.trustedSource == nil {
                            Button("Show Again") { model.setHealthItems([item], reviewed: false) }
                                .help("Move this back to the list of problems")
                                .buttonStyle(AtlasButtonStyle())
                                .fixedSize()
                        }
                    }
                    .padding(.vertical, 6)
                    if item.id != report.dismissed.last?.id { AtlasDivider() }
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

/// Items of one kind, the first few shown and the rest behind Show All.
private struct HealthKindSection: View {
    let kind: HealthItemKind
    let items: [HealthItem]
    let skills: [String: Skill]
    let model: LibraryModel
    let openSkill: (String, InspectorTab?, String?) -> Void
    let openUpdates: () -> Void
    let resolveVersions: (Skill) -> Void
    let fixable: Set<String>
    let scriptPins: [String: [HealthScriptPin]]
    let fix: (HealthItem, URL?) -> Void
    let fixAll: ([HealthItem]) -> Void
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
            // A heading counts and fixes its whole group, however many rows show under it.
            let groups = Self.groups(items)
            let shown = showingAll ? Set(items.map(\.id)) : Set(groups.flatMap { $0 }.prefix(Self.limit).map(\.id))
            let visible = groups.filter { group in group.contains { shown.contains($0.id) } }
            ForEach(visible, id: \.first!.id) { group in
                if group.count > 1 {
                    groupHeader(group)
                    ForEach(group.filter { shown.contains($0.id) }) { item in
                        row(item, inGroup: true, headingHasAdvice: Set(group.map(\.suggestion)).count == 1)
                            .padding(.leading, AtlasSpace.xl)
                    }
                } else {
                    row(group[0], inGroup: false)
                }
                if group.first?.id != visible.last?.first?.id { AtlasDivider() }
            }
            if items.count > Self.limit {
                Button(showingAll ? "Show Fewer" : "Show All \(items.count)") { showingAll.toggle() }
                    .buttonStyle(AtlasButtonStyle())
            }
        }
    }
}

extension HealthKindSection {
    /// The same problem in several skills reads once, with the skills under it. Order is kept.
    static func groups(_ items: [HealthItem]) -> [[HealthItem]] {
        var order: [String] = []
        var groups: [String: [HealthItem]] = [:]
        for item in items {
            if groups[item.title] == nil { order.append(item.title) }
            groups[item.title, default: []].append(item)
        }
        return order.compactMap { groups[$0] }
    }

    /// "4 skills", or "3 folders" when they aren't skills. Copies of one skill count once.
    static func count(_ group: [HealthItem]) -> String {
        let skills = Set(group.flatMap(\.skillIDs)).count
        if skills > 0 { return "\(skills) \(skills == 1 ? "skill" : "skills")" }
        return group[0].kind == .brokenLink ? "\(group.count) links" : "\(group.count) places"
    }

    private func row(_ item: HealthItem, inGroup: Bool, headingHasAdvice: Bool = false) -> some View {
        HealthItemRow(item: item, skills: item.skillIDs.compactMap { skills[$0] }, model: model,
                      openSkill: openSkill, openUpdates: openUpdates, resolveVersions: resolveVersions,
                      canFix: fixable.contains(item.id), pinURLs: Set(scriptPins[item.id]?.map(\.url) ?? []),
                      // Scan problems belong to no skill, so they have no siblings.
                      siblings: item.skillIDs.isEmpty ? [] : items.filter { $0.skillIDs == item.skillIDs },
                      inGroup: inGroup, headingHasAdvice: headingHasAdvice, fix: fix)
    }

    private func groupHeader(_ group: [HealthItem]) -> some View {
        // Choosing a version or a script to pin is a decision per skill, so those keep their own buttons.
        let together = group.filter { fixable.contains($0.id) && ![.duplicatePackage, .conflictingVersions].contains($0.kind) }
        let advice = Set(group.map(\.suggestion))
        return HStack(alignment: .firstTextBaseline, spacing: AtlasSpace.s) {
            SeverityBadge(severity: group[0].severity)
            VStack(alignment: .leading, spacing: 3) {
                Text(atlasMessage: group[0].title).font(AtlasFont.rowTitle).fixedSize(horizontal: false, vertical: true)
                Text(Self.count(group)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                if advice.count == 1, let text = advice.first, !text.isEmpty {
                    Text(atlasMessage: text).font(AtlasFont.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if together.count > 1 {
                Button(together.count == group.count ? "Fix All \(together.count)…" : "Fix \(together.count) of \(group.count)…") { fixAll(together) }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .fixedSize()
                    .help("Preview the changes Atlas can make to these skills")
            } else if group[0].severity == .info {
                Button("All Look OK") { model.setHealthItems(group, reviewed: true) }
                    .buttonStyle(AtlasButtonStyle())
                    .fixedSize()
                    .help("Hide these \(group.count) notes until the skills change")
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

private struct HealthItemRow: View {
    let item: HealthItem
    let skills: [Skill]
    let model: LibraryModel
    let openSkill: (String, InspectorTab?, String?) -> Void
    let openUpdates: () -> Void
    let resolveVersions: (Skill) -> Void
    let canFix: Bool
    let pinURLs: Set<URL>
    /// Items of the same kind for the same skill, such as one finding in each of six copies.
    let siblings: [HealthItem]
    /// Under a heading that already shows the title and, when it's the same for all, the advice.
    let inGroup: Bool
    let headingHasAdvice: Bool
    let fix: (HealthItem, URL?) -> Void
    @State private var expanded: Bool
    @State private var copiedPrompt = false
    /// Critical items waiting for the person to confirm they look OK.
    @State private var confirming: [HealthItem] = []
    @State private var sourceToTrust: String?

    init(item: HealthItem, skills: [Skill], model: LibraryModel,
         openSkill: @escaping (String, InspectorTab?, String?) -> Void, openUpdates: @escaping () -> Void,
         resolveVersions: @escaping (Skill) -> Void, canFix: Bool, pinURLs: Set<URL>,
         siblings: [HealthItem], inGroup: Bool, headingHasAdvice: Bool, fix: @escaping (HealthItem, URL?) -> Void) {
        self.item = item
        self.skills = skills
        self.model = model
        self.openSkill = openSkill
        self.openUpdates = openUpdates
        self.resolveVersions = resolveVersions
        self.canFix = canFix
        self.pinURLs = pinURLs
        self.siblings = siblings
        self.inGroup = inGroup
        self.headingHasAdvice = headingHasAdvice
        self.fix = fix
        _expanded = State(initialValue: item.severity == .critical)
    }

    private var folder: URL? { item.paths.first.map { URL(fileURLWithPath: $0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !inGroup { SeverityBadge(severity: item.severity) }
                VStack(alignment: .leading, spacing: 3) {
                    if !inGroup { Text(atlasMessage: item.title).font(AtlasFont.rowTitle).fixedSize(horizontal: false, vertical: true) }
                    if !item.skillIDs.isEmpty { skillLinks }
                    // No skill to name, so the place is what tells the rows apart.
                    if inGroup, item.skillIDs.isEmpty, let path = item.paths.first {
                        Text(abbreviatedPath(URL(fileURLWithPath: path))).font(AtlasFont.mono).copyable(path)
                            .lineLimit(1).truncationMode(.middle)
                            .help(item.explanation)
                    } else if item.findings.isEmpty || item.suggestion.isEmpty {
                        // With findings, the explanation is in them, one click away.
                        Text(atlasMessage: item.explanation).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Under a heading, a skill Atlas can fix needs a button, not instructions.
                    if !item.suggestion.isEmpty, !headingHasAdvice, !(inGroup && canFix) {
                        Text(atlasMessage: item.suggestion)
                            .font(AtlasFont.caption)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, 3)
                    }
                    if copiedPrompt {
                        Label("Copied. Paste it into Claude Code, Codex or another agent.", systemImage: "checkmark")
                            .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    }
                    if let managedNote {
                        Text(managedNote).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if pinURLs.count > 1 {
                    Menu("Pin Script…") {
                        ForEach(pinURLs.sorted { $0.absoluteString < $1.absoluteString }, id: \.self) { url in
                            Button(url.absoluteString) { fix(item, url) }
                        }
                    }
                    .fixedSize()
                    .help("Choose which script to download and preview")
                } else if canFix || !pinURLs.isEmpty {
                    Button(fixTitle) { fix(item, pinURLs.first) }
                        .buttonStyle(AtlasButtonStyle(prominent: !inGroup))
                        .fixedSize()
                        .help(!pinURLs.isEmpty ? "Download the script to preview a local copy" : "Preview the changes Atlas can make to fix this")
                } else if let action = recommendedAction {
                    Button(action.title, action: action.perform)
                        .buttonStyle(AtlasButtonStyle())
                        .fixedSize()
                }
                // Not on critical findings: those are read first, on the Security tab.
                if item.kind == .securityFindings, item.severity < .critical, !canFix, pinURLs.isEmpty {
                    Button("Looks OK") { model.setHealthItems([item], reviewed: true) }
                        .buttonStyle(AtlasButtonStyle())
                        .fixedSize()
                        .help("Stop counting this until the skill changes")
                }
                moreActions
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
                .padding(.leading, inGroup ? 0 : AtlasSpace.xl)
            }
        }
        .padding(.vertical, 6)
        .confirmHealthSourceTrust($sourceToTrust, model: model)
        .confirmCriticalOK($confirming, model: model)
    }

    private func markOK(_ items: [HealthItem]) {
        if items.contains(where: { $0.severity == .critical }) { confirming = items } else { model.setHealthItems(items, reviewed: true) }
    }

    private var fixTitle: String {
        if !pinURLs.isEmpty { return "Pin Script…" }
        return [.duplicatePackage, .conflictingVersions].contains(item.kind) ? "Keep One Copy…" : "Fix…"
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(item.findings) { FindingRow(finding: $0, folder: folder, compact: repeatsTitle) }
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

    /// Everything else for this item: the usual next step when Fix took its place, Finder,
    /// removing the copy, and marking the item as reviewed when the person has judged it.
    private var moreActions: some View {
        Menu {
            if canFix || !pinURLs.isEmpty, let action = recommendedAction { Button(action.title, action: action.perform) }
            if let folder {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
            }
            if let skill = skills.first, let location = affectedLocation, location.canRemove,
               [.securityFindings, .invalidManifest, .missingMetadata, .unsupportedConfiguration, .cacheOnly].contains(item.kind) {
                Button("Move Copy to Trash…") { model.reviewRemoval(of: skill, location: location) }
            }
            Divider()
            ForEach(untrustedSources, id: \.self) { source in
                Button("Trust \(source)…") { sourceToTrust = source }
            }
            if let prompt = item.agentPrompt {
                Button("Copy Prompt for an Agent") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(prompt, forType: .string)
                    copiedPrompt = true
                }
            }
            Button("Looks OK") { markOK([item]) }
            if siblings.count > 1 {
                Button("All \(siblings.count) for This Skill Look OK") { markOK(siblings) }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions")
        .accessibilityLabel("More actions for \(item.title)")
    }

    private var untrustedSources: [String] {
        guard item.kind == .securityFindings else { return [] }
        let sources = skills.flatMap(\.locations).filter { item.paths.contains($0.folder.path) }.compactMap(\.provenance)
        return Set(sources).subtracting(model.trustedHealthSources).sorted()
    }

    private var reviewsCopies: Bool {
        item.kind == .duplicatePackage || item.kind == .nameCollision
    }

    private var affectedLocation: SkillLocation? {
        skills.lazy.flatMap(\.locations).first { item.paths.contains($0.folder.path) }
    }

    /// The copy to edit: the first the person owns outright. An item can list a link to it first, or
    /// only links to it.
    private var editableLocation: SkillLocation? {
        let copies = skills.flatMap(\.locations)
        let affected = copies.filter { item.paths.contains($0.folder.path) }
        let originals = Set(affected.filter(\.linked).map(\.resolvedFolder))
        return affected.first(where: \.canBeFixedByAtlas)
            ?? copies.first { $0.canBeFixedByAtlas && originals.contains($0.resolvedFolder) }
    }

    /// Where to fix a skill file Atlas can't edit, because its owner would overwrite the change.
    private var managedNote: String? {
        guard [.invalidManifest, .missingMetadata, .missingReferencedFile].contains(item.kind),
              editableLocation == nil, let location = affectedLocation else { return nil }
        return switch location.attribution {
        case .plugin(let agent), .cache(let agent):
            "This skill comes from a \(agent == .gemini ? "Gemini CLI extension" : "\(agent.name) plugin"). Update it or tell its author, since an update would replace your edit."
        case .account(let agent):
            "\(agent.name) syncs this skill from your account. Fix it there, since the next sync would replace your edit."
        case .builtIn(let agent):
            "This skill is built into \(agent.name). A fix has to come with an update to \(agent.name)."
        default: nil
        }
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
                return ("Review", { openSkill(skill.id, .security, location.id) })
            }
        case .invalidManifest, .missingMetadata, .missingReferencedFile, .manifestSuggestions:
            if let location = editableLocation {
                return ("Edit Instructions…", { model.edit(location) })
            }
            // The original of a linked copy, outside the folders Atlas scans.
            if let location = affectedLocation, location.linked, [.personal, .project].contains(location.scope) {
                return ("Reveal Original", {
                    NSWorkspace.shared.activateFileViewerSelecting([location.resolvedFolder.appending(path: "SKILL.md")])
                })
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

    /// One finding that says what the row already says: its details leave out the title and advice.
    private var repeatsTitle: Bool {
        item.findings.count == 1 && item.findings[0].title == item.title && item.findings[0].suggestion == item.suggestion
    }

    private var detailLabel: String {
        var parts: [String] = []
        if repeatsTitle {
            parts.append("Details")
        } else if !item.findings.isEmpty { parts.append("\(item.findings.count) \(item.findings.count == 1 ? "Finding" : "Findings")") }
        if item.paths.count > 1 { parts.append("\(item.paths.count) Folders") }
        return parts.joined(separator: ", ")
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

private extension View {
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
