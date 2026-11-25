import AppKit
import AtlasCore
import SwiftUI

enum InspectorTab: String, Identifiable, CaseIterable {
    case overview = "Overview"
    case instructions = "Instructions"
    case files = "Files"
    case versions = "Versions"
    case security = "Security"
    case activity = "Activity"

    var id: Self { self }

    var helpText: String {
        switch self {
        case .overview: "Where this skill is installed, who made it, and which agents load it"
        case .instructions: "Read SKILL.md, the instructions the agent follows when it uses this skill"
        case .files: "Every file in the skill’s folder, including scripts and references"
        case .versions: "Source, updates, earlier versions and comparisons"
        case .security: "Review potential risks in this copy"
        case .activity: "Which models called this skill, from agent history on this Mac"
        }
    }
}

struct SkillInspector: View {
    @Environment(\.atlasReduceMotion) private var reduceMotion
    let skill: Skill
    let model: LibraryModel
    let openDirectorySkill: (DirectorySkill) -> Void
    @Namespace private var tabSelection
    @State private var cloudAction: ICloudSkillAction?
    @State private var installationDetails: [String: SkillInstallationDetails] = [:]
    @AppStorage(InstructionView.modeKey) private var instructionMode = InstructionView.Mode.formatted.rawValue
    @AppStorage(AuthorProfiles.settingKey) private var showAuthorProfiles = true

    private var tab: InspectorTab {
        get { model.inspectorTab }
        nonmutating set { model.inspectorTab = newValue }
    }

    private var locationID: String? {
        get { model.inspectorLocationID }
        nonmutating set { model.inspectorLocationID = newValue }
    }

    private var location: SkillLocation {
        skill.locations.first { $0.id == locationID } ?? skill.locations[0]
    }

    private struct InstallationDetailsKey: Equatable {
        let locations: [SkillLocation]
        let project: URL?
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            AtlasDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch tab {
                    case .overview: overview
                    case .instructions:
                        InstructionView(library: model.library, skill: skill, location: location)
                            .id(location.id)
                    case .files:
                        // Keyed on the fingerprint too, so the list re-reads after a rescan finds changes.
                        SkillFiles(library: model.library, folder: location.folder)
                            .id(location.id + (location.fingerprint ?? ""))
                    case .versions:
                        SkillVersionsView(model: model, skill: skill, location: location)
                            .id(location.id)
                    case .security:
                        SkillSecurityView(model: model, location: location)
                            .id(location.id)
                    case .activity: activity
                    }
                }
                .frame(maxWidth: 800, alignment: .leading)
                .padding(.horizontal, AtlasSpace.xl)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(tab)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .background(AtlasColor.canvas)
        .alert(cloudTitle, isPresented: Binding(
            get: { cloudAction != nil },
            set: { if !$0 { cloudAction = nil } }
        ), presenting: cloudAction) { action in
            switch action {
            case .add:
                Button("Add to iCloud") { Task { await model.updateICloud(action) } }
            case .stop:
                Button("Stop Syncing", role: .destructive) { Task { await model.updateICloud(action) } }
            case .restore:
                EmptyView()
            }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            switch action {
            case .add(_, let agent):
                Text("Atlas will share this folder, including its supporting files, with \(agent.name) on your other Macs.")
            case .stop:
                Text("Atlas removes the shared copy from iCloud Drive. Each Mac keeps its installed copy.")
            case .restore:
                EmptyView()
            }
        }
    }

    private var cloudTitle: String {
        switch cloudAction {
        case .add: "Sync this skill with iCloud?"
        case .stop: "Stop syncing this skill?"
        default: ""
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 16) {
                    skillHeading.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    skillActions
                }
                VStack(alignment: .leading, spacing: 12) {
                    skillHeading
                    skillActions
                }
            }

            tabs

            if [.instructions, .files, .versions, .security].contains(tab), skill.locations.count > 1 {
                Picker("Copy", selection: Binding(get: { location.id }, set: { locationID = $0 })) {
                    ForEach(skill.locations) { row in
                        Text(InstructionView.shortPath(row)).tag(row.id)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Choose the installed copy to inspect. Currently showing \(location.folder.path).")
            }
        }
        .frame(maxWidth: 800, alignment: .leading)
        .padding(.horizontal, AtlasSpace.xl)
        .padding(.top, AtlasSpace.xl)
        .padding(.bottom, AtlasSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var skillHeading: some View {
        HStack(alignment: .center, spacing: 12) {
            headerIcon
            VStack(alignment: .leading, spacing: 4) {
                Text(skill.manifest.name)
                    .atlasTitle()
                    .lineLimit(2)
                    .copyable(skill.manifest.name)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: AtlasSpace.xs) {
                    if let author = (tab == .overview || tab == .activity) ? skill.author : location.author {
                        if let profile = author.profile {
                            Link(author.byline, destination: profile)
                                .help("\(author.help). Opens \(profile.absoluteString)")
                        } else {
                            Text(author.byline).help(author.help)
                        }
                        Text("·").accessibilityHidden(true)
                    }
                    Text(skill.isCacheOnly ? "Plugin Cache" : "\(skill.locations.count) \(skill.locations.count == 1 ? "copy" : "copies") on this Mac")
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            }
        }
    }

    /// The author's avatar when the skill has one on GitHub, otherwise the package tile.
    @ViewBuilder
    private var headerIcon: some View {
        if let author = skill.author, showAuthorProfiles, let login = author.login {
            AuthorAvatar(name: author.name, image: AuthorProfiles.shared.loadedAvatar(for: login), size: 44)
                .task(id: login) { await AuthorProfiles.shared.load(login) }
        } else {
            PackageIcon(size: 44)
        }
    }

    private static func hasDates(_ location: SkillLocation) -> Bool {
        // Cached plugin copies are Codex's internal copies: their dates don't describe the skill.
        guard location.scope != .cache else { return false }
        return location.manifest.publishedDate != nil || location.manifest.updatedDate != nil || location.modifiedAt != nil
            || location.provenance != nil || location.directorySkill != nil
    }

    private var skillActions: some View {
        HStack(spacing: 8) {
            let favourite = model.favourites.contains(skill.id)
            Button { withAnimation(reduceMotion ? nil : AtlasMotion.press) { model.toggleFavourite(skill.id) } } label: {
                Label(favourite ? "Remove from Favourites" : "Add to Favourites", systemImage: favourite ? "star.fill" : "star")
                    .labelStyle(.iconOnly)
                    .contentTransition(.symbolEffect(.replace))
            }
            .help(favourite ? "Remove from Favourites" : "Add to Favourites")
            Button { model.reviewImport(folder: location.folder) } label: {
                Label("Install Copy…", systemImage: "plus")
            }
            .help("Install a copy for another agent or project")
            Menu {
                Button("Edit Instructions…") { model.edit(location) }
                    .disabled(location.scope == .cache)
                if skill.locations.contains(where: \.canRemove) {
                    Divider()
                    Button("Remove Copies…", role: .destructive) { model.reviewRemoval(of: skill) }
                }
            } label: {
                Label("More Skill Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .help("More skill actions")
        }
        .buttonStyle(AtlasButtonStyle())
        .fixedSize()
    }

    private var tabs: some View {
        ViewThatFits(in: .horizontal) {
            tabBar.fixedSize(horizontal: true, vertical: false)
            Picker("Skill Details", selection: Binding(get: { tab }, set: { tab = $0 })) {
                ForEach(InspectorTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }

    /// A click slides the pill to the new tab. ⌘1–⌘6 is used constantly, so from the keyboard it
    /// jumps: an animation there only puts a delay between the key and the result.
    private func select(_ option: InspectorTab) {
        guard NSApp.currentEvent?.type == .keyDown else {
            tab = option
            return
        }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { tab = option }
    }

    private var tabBar: some View {
        let shape = RoundedRectangle(cornerRadius: 11)
        return HStack(spacing: 4) {
            ForEach(Array(InspectorTab.allCases.enumerated()), id: \.element) { index, option in
                let selected = tab == option
                Button { select(option) } label: {
                    Text(option.rawValue)
                        .font(AtlasFont.label)
                        .foregroundStyle(selected ? AtlasColor.ink : AtlasColor.muted)
                        .lineLimit(1)
                        .padding(.horizontal, AtlasSpace.s)
                        .frame(minHeight: 30)
                        .contentShape(Rectangle())
                        .background {
                            if selected {
                                if reduceMotion {
                                    tabIndicator.transition(.opacity)
                                } else {
                                    tabIndicator.matchedGeometryEffect(id: "selection", in: tabSelection)
                                }
                            }
                        }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                .help("\(option.helpText) (⌘\(index + 1))")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(AtlasSpace.xs)
        .background(AtlasColor.fill, in: shape)
        .overlay(shape.strokeBorder(AtlasColor.border).allowsHitTesting(false))
        .animation(reduceMotion ? AtlasMotion.reducedSelection : AtlasMotion.selection, value: tab)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skill Details")
    }

    private var tabIndicator: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return shape.fill(AtlasColor.canvas).overlay(shape.strokeBorder(AtlasColor.border))
    }

    private var overview: some View {
        Group {
            if !skill.manifest.description.isEmpty {
                Text(skill.manifest.description)
                    .font(AtlasFont.detail)
                    .foregroundStyle(AtlasColor.muted)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if skill.hasDifferentPackages && !skill.isCacheOnly {
                VersionResolver(skill: skill, model: model) { source in
                    locationID = source.id
                    if source.fingerprint == nil {
                        instructionMode = InstructionView.Mode.compare.rawValue
                        tab = .instructions
                    } else {
                        tab = .versions
                    }
                }
            } else if skill.hasDifferentInstructions {
                HStack(spacing: 10) {
                    Label("These copies have different instructions.", systemImage: "square.on.square")
                        .foregroundStyle(AtlasColor.muted)
                    Spacer(minLength: 0)
                    Button("Compare Versions") {
                        instructionMode = InstructionView.Mode.compare.rawValue
                        tab = .instructions
                    }
                    .buttonStyle(AtlasButtonStyle())
                    .help("See line by line where the copies’ instructions differ")
                }
                .help("Agents may behave differently depending on which copy they load")
                .padding(AtlasSpace.m)
                .atlasCallout()
            }

            if let warning = skill.manifest.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
            }

            DetailGroup(title: "Copies on This Mac") {
                if skill.locations.contains(where: { $0.scope == .cache }) {
                    Button("Review Plugin Cache…") { model.reviewingPluginCache = true }
                        .buttonStyle(AtlasButtonStyle())
                        .help("See which plugin versions you can move to Trash")
                }
                ForEach(skill.locations) { row in
                    LocationRow(
                        location: row,
                        installation: installationDetails[row.id],
                        cloudAgents: model.iCloudEnabled && !model.iCloudWorking &&
                            row.scope == .personal && !row.linked && !row.isICloudManaged && row.manifest.warning == nil
                            ? row.agents : [],
                        canStopSyncing: row.isICloudManaged && !model.iCloudWorking,
                        open: {
                            locationID = row.id
                            tab = .instructions
                        },
                        trash: { model.reviewRemoval(of: skill, location: row) },
                        addToICloud: { cloudAction = .add(row, $0) },
                        stopSyncing: { cloudAction = .stop(row) },
                        openDirectorySkill: openDirectorySkill,
                        reviewInstall: { model.reviewImport(folder: row.folder) },
                        reviewReinstall: { model.reviewImport(folder: row.folder, reinstalling: row) }
                    )
                    if row.id != skill.locations.last?.id { AtlasDivider().padding(.vertical, AtlasSpace.xs) }
                }
            }
            .task(id: InstallationDetailsKey(locations: skill.locations, project: model.project)) {
                let details = await model.library.installationDetails(for: skill.locations, project: model.project)
                if !Task.isCancelled { installationDetails = details }
            }

            // Only when there's something to show: a cached plugin copy often has no dates and no source.
            if Self.hasDates(location) {
                DetailGroup(title: "Skill Dates") {
                    if skill.locations.count > 1 {
                        Picker("Dates for", selection: Binding(get: { location.id }, set: { locationID = $0 })) {
                            ForEach(skill.locations) { row in
                                Text(InstructionView.shortPath(row)).tag(row.id)
                            }
                        }
                    }
                    SkillDateDetails(location: location, library: model.library, project: model.project)
                        .id(location.id)
                }
            }

            if !skill.manifest.metadata.isEmpty {
                DisclosureGroup("Details from the Skill File") {
                    ForEach(skill.manifest.metadata.keys.sorted(), id: \.self) { key in
                        let value = skill.manifest.metadata[key] ?? ""
                        LabeledContent(key == "model" ? "Declared model" : key.replacingOccurrences(of: "-", with: " ").capitalized) {
                            if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()) {
                                Link(value, destination: url)
                                    .multilineTextAlignment(.trailing)
                                    .help("Open \(value)")
                            } else {
                                Text(value)
                                    .multilineTextAlignment(.trailing)
                                    .copyable(value)
                            }
                        }
                    }
                }
            }

            if let author = skill.author {
                AuthorCard(author: author)
            }
        }
    }

    private var activity: some View {
        DetailGroup(title: "Model Activity") {
            if let summary = model.activitySummary {
                let detail = summary.details(for: skill.id)
                if detail.byModel.isEmpty {
                    Text("This skill didn’t appear in the history Atlas scanned.")
                        .foregroundStyle(AtlasColor.muted)
                }
                ForEach(detail.byModel) { row in
                    let name = row.isUnknown ? "Unknown model" : row.id
                    let uses = row.counts.observed + row.counts.inferred
                    HStack(alignment: .top, spacing: AtlasSpace.m) {
                        Image(systemName: "cpu").foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                            Text(name).font(AtlasFont.rowTitle).copyable(name)
                            Text(modelDetail(row))
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                        }
                        Spacer()
                        Text("\(uses) \(uses == 1 ? "use" : "uses")")
                            .font(AtlasFont.metadata)
                            .foregroundStyle(AtlasColor.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
                AtlasDivider()
                ForEach(Library.activityAgents.filter(summary.scannedAgents.contains)) { agent in
                    if let coverage = summary.coverage[agent] {
                        Text("\(agent.name) · \(coverage.files) \(coverage.files == 1 ? "file" : "files") read"
                             + (coverage.skipped > 0 ? ", \(coverage.skipped) skipped" : "")
                             + (coverage.refreshedAt.map { " · \(formattedDate($0))" } ?? ""))
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                    }
                }
            } else {
                Text("Scan local history to see which models used this skill.")
                    .foregroundStyle(AtlasColor.muted)
            }

            ActivityScanButton(model: model)
            Text("Atlas counts successful uses across all copies. Possible uses, such as Codex reading SKILL.md, are included and labelled.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modelDetail(_ row: ActivitySummary.Breakdown) -> String {
        var parts: [String] = []
        if let last = row.counts.lastUsed { parts.append("Last used \(formattedDate(last))") }
        if row.counts.inferred > 0 { parts.append("\(row.counts.inferred) possible") }
        if row.counts.failures > 0 { parts.append("\(row.counts.failures) failed") }
        return parts.joined(separator: " · ")
    }
}

private struct LocationRow: View {
    let location: SkillLocation
    let installation: SkillInstallationDetails?
    let cloudAgents: [Agent]
    let canStopSyncing: Bool
    let open: () -> Void
    let trash: () -> Void
    let addToICloud: (Agent) -> Void
    let stopSyncing: () -> Void
    let openDirectorySkill: (DirectorySkill) -> Void
    let reviewInstall: () -> Void
    let reviewReinstall: () -> Void

    private var primaryPath: String { abbreviatedPath(location.folder) }

    private var scopeLabel: String {
        let scope = if location.isICloudManaged {
            "\(location.scope.rawValue) · iCloud Sync"
        } else if location.linked {
            "\(location.scope.rawValue) · Linked folder"
        } else {
            location.scope.rawValue
        }
        let state = switch location.availability {
        case .enabled: "\(scope) · Enabled"
        case .disabled: "\(scope) · Disabled"
        default: scope
        }
        return location.manifest.version.map { "\(state) · \($0)" } ?? state
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.s) {
            HStack(alignment: .top, spacing: AtlasSpace.s) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(scopeLabel).font(AtlasFont.rowTitle)
                    if let attribution = installation?.attribution, location.scope != .cache {
                        Text(attribution.caption(linked: location.linked))
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    agentDirectories
                }
                Spacer(minLength: 0)
                Menu {
                    Button("View Instructions", action: open)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([location.file])
                    }
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(location.id, forType: .string)
                    }
                    if canStopSyncing {
                        Button("Stop Syncing…", action: stopSyncing)
                    } else if cloudAgents.count == 1, let agent = cloudAgents.first {
                        Button("Add to iCloud…") { addToICloud(agent) }
                    } else if !cloudAgents.isEmpty {
                        Menu("Add to iCloud") {
                            ForEach(cloudAgents) { agent in
                                Button { addToICloud(agent) } label: {
                                    Label {
                                        Text("\(agent.name)…")
                                    } icon: {
                                        AgentLogo.menuImage(for: agent)
                                    }
                                }
                            }
                        }
                    }
                    if location.canRemove {
                        Divider()
                        Button("Remove Copy…", role: .destructive, action: trash)
                    }
                } label: {
                    Label("Location Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let recommendation = installation?.recommendation { reinstallAdvice(recommendation) }
            DisclosureGroup("Folder Details") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(primaryPath)
                        .font(AtlasFont.mono)
                        .copyable(primaryPath)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(dateSummary)
                        .help(dateDetail)
                    if let directorySkill = location.directorySkill {
                        Button {
                            openDirectorySkill(directorySkill)
                        } label: {
                            Label("Skills.sh · \(directorySkill.source)", systemImage: "globe")
                        }
                        .buttonStyle(.link)
                        .help("Open this source in Discover")
                    } else if let origin = location.origin {
                        Text("Source \(origin)").lineLimit(2).copyable("Source \(origin)")
                    }
                }
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
        }
    }

    private func reinstallAdvice(_ recommendation: DirectInstallRecommendation) -> some View {
        let canReinstall = recommendation == .unrecorded && location.canReinstallInPlace
        return VStack(alignment: .leading, spacing: 4) {
            Label("Reinstall Recommended", systemImage: "arrow.down.circle")
                .font(AtlasFont.label)
            Text(canReinstall ? "Atlas found this folder without an install record. Reinstall these files to manage this copy in Atlas." : recommendation.reinstallMessage)
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AtlasSpace.s) {
                if canReinstall {
                    Button("Reinstall…", action: reviewReinstall)
                        .help("Review the local files and reinstall in this folder")
                } else if location.fingerprint != nil, location.manifest.warning == nil {
                    Button("Install Copy…", action: reviewInstall)
                        .help("Review this copy and choose an install destination")
                }
                if let source = location.directorySkill {
                    Button("Open Original Source") { openDirectorySkill(source) }
                } else if let origin = location.origin, GitHubReference(origin) != nil,
                          let url = URL(string: origin), url.scheme == "https" {
                    Link("Open Original Source", destination: url)
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .font(AtlasFont.caption)
        }
    }

    private var dateSummary: String {
        let short = { (date: Date) in date.formatted(date: .abbreviated, time: .omitted) }
        var parts = [location.installedAt.map { "Installed \(short($0))" } ?? "First seen \(short(location.firstSeen))"]
        if let date = location.modifiedAt { parts.append("Edited \(short(date))") }
        return parts.joined(separator: " · ")
    }

    private var dateDetail: String {
        var lines: [String] = []
        if let date = location.installedAt { lines.append("Install record \(formattedDate(date))") }
        lines.append("First seen \(formattedDate(location.firstSeen))")
        if let date = location.folderCreatedAt { lines.append("Folder created \(formattedDate(date))") }
        if let date = location.modifiedAt { lines.append("Instructions modified \(formattedDate(date))") }
        return lines.joined(separator: "\n")
    }

    private var agentDirectories: some View {
        Group {
            if location.scope == .cache {
                Label {
                    Text(installation?.attribution?.caption(linked: false) ?? "Cached by Codex. This copy may be inactive.")
                } icon: {
                    AgentLogo(agent: .codex)
                }
            } else {
                HStack(spacing: 8) {
                    // Logos only for the agents the text names; the count lives in the text, once.
                    HStack(spacing: AtlasSpace.xs) {
                        ForEach(location.agents.prefix(location.agents.count <= 3 ? 3 : 2)) { AgentLogo(agent: $0) }
                    }
                    .fixedSize()
                    .accessibilityHidden(true)
                    Text(agentSummary).lineLimit(1)
                }
                .help(location.agents.map(\.name).joined(separator: ", "))
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Agent directories: \(location.agents.map(\.name).joined(separator: ", "))")
            }
        }
        .font(AtlasFont.label)
        .foregroundStyle(AtlasColor.muted)
    }

    /// "Codex, Cursor and 15 more". Hover lists every agent.
    private var agentSummary: String {
        let names = location.agents.map(\.name)
        if names.isEmpty { return "No known agent reads this folder" }
        if names.count <= 3 { return names.formatted(.list(type: .and)) }
        return "\(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) more"
    }
}

private extension SkillInstallAttribution {
    func caption(linked: Bool) -> String {
        switch self {
        case .atlas: linked ? "Target installed by Skills Atlas" : "Installed by Skills Atlas"
        case .atlasManaged: linked ? "Target managed by Skills Atlas" : "Managed by Skills Atlas"
        case .skillsCLI: linked ? "Target installed by Skills CLI" : "Installed by Skills CLI"
        case .iCloud: linked ? "Target restored from iCloud" : "Restored from iCloud"
        case .plugin(let agent): agent == .gemini ? "Provided by a Gemini CLI extension" : "Provided by a \(agent.name) plugin"
        case .cache(let agent): "Cached by \(agent.name). This copy may be inactive."
        case .builtIn(let agent): "Built into \(agent.name)"
        case .account(let agent): "Synced by \(agent.name)"
        }
    }
}

private extension DirectInstallRecommendation {
    var reinstallMessage: String {
        switch self {
        case .unrecorded:
            "Atlas found this folder without an install record. Reinstall from the original source to record where the skill came from."
        case .linked:
            "This folder points to another copy. Reinstall from the original source if this agent needs its own copy."
        case .plugin:
            "A plugin provides this copy. Reinstall from the original source if you want to manage the skill separately."
        case .pluginCache:
            "This copy is in a plugin cache. Reinstall from the original source to give your agent a direct copy."
        case .iCloud:
            "iCloud restored this copy. Reinstall from the original source if you want to manage it separately."
        }
    }
}

struct DetailGroup<Content: View>: View {
    let title: String
    var icon: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        AtlasCard {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    if let icon {
                        Image(systemName: icon)
                            // The title is semibold; symbols can't read that weight from the custom font.
                            .fontWeight(.semibold)
                            .frame(width: 16)
                            .foregroundStyle(AtlasColor.muted)
                            .accessibilityHidden(true)
                    }
                    Text(title).accessibilityAddTraits(.isHeader)
                }
                .font(AtlasFont.section)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AtlasSpace.l)
                .padding(.top, AtlasSpace.l)
                VStack(alignment: .leading, spacing: AtlasSpace.m) { content }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AtlasSpace.l)
                    .padding(.top, AtlasSpace.m)
                    .padding(.bottom, AtlasSpace.l)
            }
        }
    }
}

struct InstructionView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case formatted = "Formatted", source = "Source", compare = "Compare"
        var id: Self { self }
    }

    static let modeKey = "instructionsMode"

    let library: Library
    let skill: Skill
    let location: SkillLocation
    @Environment(\.atlasReduceMotion) private var reduceMotion
    @AppStorage(modeKey) private var storedMode = Mode.formatted.rawValue
    @State private var instructions: SkillInstructions?
    @State private var errorMessage: String?
    @State private var compareID: String?
    @State private var comparison: SkillInstructions?
    @State private var comparisonError: String?
    @State private var copied = false

    private var versions: [SkillLocation] { skill.otherVersions(than: location) }
    private var modes: [Mode] { versions.isEmpty ? [.formatted, .source] : Mode.allCases }
    private var mode: Mode {
        let mode = Mode(rawValue: storedMode) ?? .formatted
        return modes.contains(mode) ? mode : .formatted
    }
    private var compareLocation: SkillLocation? { versions.first { $0.id == compareID } ?? versions.first }

    var body: some View {
        Group {
            controls
            if let instructions {
                switch mode {
                case .formatted:
                    if instructions.body.isEmpty { emptyBody } else { MarkdownDocument(source: instructions.body) }
                case .source:
                    if !instructions.frontmatter.isEmpty {
                        DisclosureGroup("Skill File Header") {
                            documentText(instructions.frontmatter).padding(.top, AtlasSpace.s)
                        }
                        .help("The YAML header between the --- lines. Agents read the name and description here to decide when to use the skill.")
                        AtlasDivider()
                    }
                    if instructions.body.isEmpty { emptyBody } else { documentText(instructions.body) }
                case .compare:
                    if let comparison, let other = compareLocation {
                        InstructionDiff(base: Self.fullText(instructions), other: Self.fullText(comparison),
                                        baseLabel: Self.shortPath(location), otherLabel: Self.shortPath(other))
                            .id(other.id)
                    } else if let comparisonError {
                        Label(comparisonError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(AtlasColor.muted)
                    } else {
                        AtlasProgress("Reading the other version…")
                    }
                }
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
            } else {
                AtlasProgress("Reading instructions…")
            }
        }
        .task(id: location.modifiedAt) {
            errorMessage = nil
            do {
                let document = try await library.instructions(for: location.file)
                if !Task.isCancelled { instructions = document }
            } catch {
                if !Task.isCancelled {
                    instructions = nil
                    errorMessage = error.localizedDescription
                }
            }
        }
        .task(id: mode == .compare ? compareLocation?.id : nil) {
            guard mode == .compare, let other = compareLocation else { return }
            comparison = nil
            comparisonError = nil
            do {
                let document = try await library.instructions(for: other.file)
                if !Task.isCancelled { comparison = document }
            } catch {
                if !Task.isCancelled { comparisonError = error.localizedDescription }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    modePicker
                    Spacer(minLength: 0)
                    documentActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    modePicker
                    documentActions
                }
            }
            if mode == .compare, versions.count > 1 {
                Picker("With", selection: Binding(get: { compareLocation?.id ?? "" }, set: { compareID = $0 })) {
                    ForEach(versions) { Text(Self.shortPath($0)).tag($0.id) }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .help("Choose a copy to compare. This list shows copies whose instructions differ.")
            }
        }
    }

    private var modePicker: some View {
        AtlasSegmentedControl(
            title: "View",
            options: modes,
            selection: Binding(get: { mode }, set: { storedMode = $0.rawValue }),
            label: \.rawValue
        ) { mode in
            switch mode {
            case .formatted: "Read the instructions with headings and lists rendered"
            case .source: "The exact SKILL.md text, including the frontmatter"
            case .compare: "Line-by-line differences from another copy"
            }
        }
    }

    private var documentActions: some View {
        HStack(spacing: 8) {
            Button {
                guard let instructions else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(Self.fullText(instructions), forType: .string)
                copied = true
            } label: {
                Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .help("Copy the whole SKILL.md, frontmatter included, to the clipboard")
            .disabled(instructions == nil)
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
            Button {
                ExternalEditor.open(location.file)
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            .help("Open SKILL.md in your default editor. Changes apply to this copy only.")
        }
        .buttonStyle(AtlasButtonStyle())
        .fixedSize()
    }

    private var emptyBody: some View {
        Text("This copy has no written instructions.")
            .foregroundStyle(AtlasColor.muted)
            .help("Agents only see the name and description. Add instructions below the closing --- line.")
    }

    private func documentText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(AtlasFont.code)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func fullText(_ document: SkillInstructions) -> String {
        document.frontmatter.isEmpty ? document.body : "---\n\(document.frontmatter)\n---\n\n\(document.body)"
    }

    /// The part that tells copies apart: `.claude/skills/name` rather than a long shared prefix.
    static func shortPath(_ location: SkillLocation) -> String {
        let parts = location.folder.pathComponents
        let tail = parts.suffix(3).joined(separator: "/")
        switch location.scope {
        case .personal: return abbreviatedPath(location.folder)
        case .project: return "Project · \(tail)"
        default: return "Cache · \(tail)"
        }
    }
}

private struct SkillFiles: View {
    let library: Library
    let folder: URL
    @State private var listing: Result<PackageInventory, Error>?

    var body: some View {
        DetailGroup(title: "Files in This Copy") {
            switch listing {
            case .success(let inventory):
                if inventory.files.isEmpty {
                    Text("There are no readable files in this skill folder.").foregroundStyle(AtlasColor.muted)
                } else {
                    PackageFileList(entries: inventory.entries, excluded: inventory.excluded,
                                    root: folder.resolvingSymlinksInPath())
                }
                if let limit = inventory.limitMessage {
                    Label(limit + " Atlas shows the files it read before stopping.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasColor.muted)
                }
                if let fingerprint = inventory.fingerprint {
                    Text("Fingerprint \(fingerprint.dropFirst("sha256:".count).prefix(12))")
                        .font(AtlasFont.mono)
                        .foregroundStyle(AtlasColor.muted)
                        .copyable(String(fingerprint.dropFirst("sha256:".count)))
                        .help("SHA-256 of every file and folder in the package. Copies with the same fingerprint are identical.")
                }
            case .failure(let error):
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.muted)
            case nil:
                AtlasProgress("Reading files…")
            }
        }
        .task(id: folder) {
            listing = nil
            let result: Result<PackageInventory, Error>
            do { result = .success(try await library.inventory(folder: folder)) } catch { result = .failure(error) }
            if !Task.isCancelled { listing = result }
        }
    }
}

private func formattedDate(_ date: Date) -> String {
    date.formatted(date: .abbreviated, time: .shortened)
}
