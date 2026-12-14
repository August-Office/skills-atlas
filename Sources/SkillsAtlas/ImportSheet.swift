import AtlasCore
import SwiftUI

/// Settings → General → Install One Copy for All Agents.
enum InstallSetting {
    static let oneCopyKey = "installOneCopyForAllAgents"
}

struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    let request: ImportRequest
    let model: LibraryModel
    @AppStorage("installAgents") private var storedAgents = Agent.codex.rawValue
    @State private var inProject = false
    @State private var installing = false
    @State private var showingInstructions = false
    @State private var showingFiles = false
    @State private var error: String?
    @State private var security = SecurityState.checking
    @State private var showingSecurity = false
    @State private var confirmCritical = false
    @State private var plan: [InstallTarget] = []
    @State private var plannedKey: String?
    @State private var destinations: [Agent: URL] = [:]
    @State private var installed: Set<Agent> = []
    /// Agents whose destination folder already exists. Checked off the main actor with `destinations`.
    @State private var existing: Set<Agent> = []
    @State private var failures: [Agent: String] = [:]
    @State private var showAllAgents = false
    @AppStorage(InstallSetting.oneCopyKey) private var installOneCopy = true
    /// Folders that got a link to the real copy rather than a copy of their own.
    @State private var linked: Set<Agent> = []
    /// Folders that should have been links but got a copy, with why.
    @State private var notes: [Agent: String] = [:]
    /// The real copy a linked install made, so a retry after a failure links to it instead of making another.
    @State private var realCopy: (agent: Agent, name: String)?
    /// Set when the install finished while affected agents are running, or with notes to read, so the sheet stays to say so.
    @State private var finished: (agents: Set<Agent>, running: [RunningAgent], skillID: String?)?

    private var project: URL? { inProject ? model.project : nil }

    private var agents: Set<Agent> {
        get { Set(storedAgents.split(separator: ",").compactMap { Agent(rawValue: String($0)) }) }
        nonmutating set { storedAgents = Agent.allCases.filter(newValue.contains).map(\.rawValue).joined(separator: ",") }
    }

    /// The fewest folders that reach the chosen agents, as planned by `Library.installTargets`.
    private var targets: [Agent] { plan.map(\.agent) }
    private var destinationKey: String { storedAgents + (project?.path ?? "") }

    /// A nonisolated async function runs on the global executor in this language mode.
    private nonisolated static func existingDestinations(_ paths: [Agent: URL]) async -> Set<Agent> {
        Set(paths.filter { FileManager.default.fileExists(atPath: $0.value.path) }.keys)
    }

    private var pending: [Agent] { targets.filter { !installed.contains($0) && !existing.contains($0) } }

    /// One real copy and links to it, when the setting is on and the install needs several
    /// personal folders. Folders that already have the skill are left out.
    private var linkedPlan: LinkedInstallPlan? {
        guard installOneCopy else { return nil }
        return LinkedInstallPlan(targets: plan.filter { pending.contains($0.agent) }, project: project)
    }
    private var isReinstall: Bool { request.reinstallLocation != nil }
    private var action: String { isReinstall ? "Reinstall" : "Install" }
    private var canSubmit: Bool {
        guard !installing, request.manifest.warning == nil, request.blocker == nil,
              case .reviewed = security else { return false }
        if isReinstall { return true }
        return plannedKey == destinationKey && !pending.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            HStack(spacing: 12) {
                PackageIcon(size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(action) \(request.manifest.name)").atlasHeading()
                        .accessibilityAddTraits(.isHeader)
                    Group {
                        if let author = request.manifest.author {
                            Text("By \(author)").help("Credited in SKILL.md")
                        } else if case .directory(let package) = request.source,
                                  let owner = package.page.pathComponents.dropFirst().first {
                            Text("Published by \(owner)").help("Owner of this skill’s source on Skills.sh")
                        }
                    }
                    .foregroundStyle(AtlasColor.muted)
                }
            }
            if let finished {
                VStack(alignment: .leading, spacing: AtlasSpace.m) {
                    Label(linked.isEmpty ? "Installed." : "Installed once, with \(linked.count) \(linked.count == 1 ? "link" : "links") to the copy.",
                          systemImage: "checkmark.circle.fill")
                    ForEach(plan.filter { notes[$0.agent] != nil }, id: \.agent) { target in
                        Label("\(target.agent.name): \(notes[target.agent] ?? "")", systemImage: "info.circle")
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    RestartReminder(agents: finished.agents, model: model, known: finished.running)
                    if let skill = model.skills.first(where: { $0.id == finished.skillID }) {
                        SkillFirstUse(skill: skill, model: model)
                    }
                }
                AtlasDivider()
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            } else {
                form
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 520)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(installing)
        .onAppear(perform: applySuggestions)
        .onDisappear {
            // Downloads wait in a private temporary folder until reviewed. Remove it either way.
            if case .staged(let staged) = request.source { staged.discard() }
        }
        .task {
            await reviewSecurity()
        }
        .alert("\(action) Despite Critical Findings?", isPresented: $confirmCritical) {
            Button("Cancel", role: .cancel) {}
            Button("\(action) Anyway", role: .destructive) { Task { await install() } }
        } message: {
            Text("Atlas found \(criticalCount) critical \(criticalCount == 1 ? "pattern" : "patterns") in this skill. Read the findings before an agent uses it.")
        }
        .task(id: destinationKey) {
            guard !isReinstall else { return }
            error = nil
            let key = destinationKey
            let planned = await model.library.installTargets(for: agents, project: project)
            var paths: [Agent: URL] = [:]
            for target in planned {
                paths[target.agent] = await model.library.destination(for: request.manifest.name, agent: target.agent, project: project)
            }
            let found = await Self.existingDestinations(paths)
            guard !Task.isCancelled else { return }
            plannedKey = key
            plan = planned
            destinations = paths
            existing = found
            installed = []
            linked = []
            realCopy = nil
            failures = [:]
            notes = [:]
        }
    }

    @ViewBuilder
    private var form: some View {
        ViewThatFits(in: .vertical) {
            review.fixedSize(horizontal: false, vertical: true)
            ScrollView { review }
        }
        .frame(maxHeight: 420)
        AtlasDivider()
        HStack {
            if installing {
                AtlasProgress(isReinstall ? "Reinstalling…" : "Installing…")
            } else if case .failed = security {
                Button("Retry Review") {
                    security = .checking
                    Task { await reviewSecurity() }
                }
                .buttonStyle(AtlasButtonStyle())
            } else if !isReinstall, plannedKey == destinationKey, pending.isEmpty, installed.isEmpty {
                // Say why Install is unavailable instead of leaving a grey button to decode.
                Text(agents.isEmpty ? "Choose at least one agent." : "The chosen agents already have this skill.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !isReinstall, plannedKey == destinationKey, !pending.isEmpty {
                let chosen = plan.filter { pending.contains($0.agent) }.flatMap(\.serves).map(\.name).joined(separator: ", ")
                VStack(alignment: .leading, spacing: 2) {
                    Text(chosen).font(AtlasFont.label).lineLimit(1).help(chosen)
                    Text(project?.lastPathComponent ?? "All My Projects")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(1)
                        .help(project?.path ?? "Personal skill folders")
                }
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .buttonStyle(AtlasButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(installing)
            Button(pending.count > 1 ? "Install in \(pending.count) Folders" : action) {
                if criticalCount > 0 { confirmCritical = true } else { Task { await install() } }
            }
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
            .disabled(!canSubmit)
            .help(security == .checking ? "Atlas is reviewing the package. Install is available when it finishes."
                  : isReinstall ? "Back up and reinstall this copy in the same folder"
                  : pending.isEmpty ? "Choose at least one agent that doesn’t have this skill yet"
                  : linkedPlan.map { "Copy the skill into 1 folder and link \($0.links.count == 1 ? "1 more" : "\($0.links.count) more") to it" }
                  ?? "Copy the skill into \(pending.count == 1 ? "1 folder" : "\(pending.count) folders")")
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            if !request.manifest.description.isEmpty {
                Text(request.manifest.description).lineLimit(4).foregroundStyle(AtlasColor.muted)
            }
            if case .directory(let package) = request.source {
                Link(destination: package.page) {
                    Label(package.page.path.dropFirst(), systemImage: "arrow.up.right.square")
                        .font(AtlasFont.mono)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                DisclosureGroup("Skill Instructions", isExpanded: $showingInstructions) {
                    ScrollView {
                        Text(verbatim: package.instructions.body)
                            .font(AtlasFont.code)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 180)
                }
                .help("Read what this skill tells the agent before you install it")
            }
            if let warning = request.manifest.warning {
                Label(warning, systemImage: "exclamationmark.triangle")
            }
            securitySection
            if let location = request.reinstallLocation {
                DetailGroup(title: "Reinstall in This Folder", icon: "folder") {
                    Text(abbreviatedPath(location.folder))
                        .font(AtlasFont.mono)
                        .textSelection(.enabled)
                    Text("This copy is backed up first.")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                }
            } else {
                installationLocation.disabled(installing)
            }
            if let blocker = request.blocker {
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            let files = request.entries.filter { $0.kind != .directory }
            if !files.isEmpty {
                DisclosureGroup("Files to Install (\(files.count))", isExpanded: $showingFiles) {
                    ScrollView {
                        PackageFileList(entries: request.entries, excluded: request.excluded)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 220)
                }
                .onAppear {
                    // Hidden and executable files deserve a look before installing.
                    if files.contains(where: { $0.isHidden || $0.isExecutable }) { showingFiles = true }
                }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(AtlasColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Starts from the choices a pasted Skills CLI command asked for. They stay editable.
    private func applySuggestions() {
        if !request.suggestedAgents.isEmpty { agents = Set(request.suggestedAgents) }
        if let personal = request.suggestedPersonal { inProject = !personal && model.project != nil }
    }

    /// Installed agents and agents already selected, unless the person asks for all of them.
    private var listedAgents: [Agent] {
        if showAllAgents || model.relevantAgents.isEmpty { return Agent.allCases }
        let relevant = Set(model.relevantAgents).union(agents)
        return Agent.allCases.filter(relevant.contains)
    }

    private var installationLocation: some View {
        DetailGroup(title: "Choose Agents", icon: "person.2") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                ForEach(listedAgents) { agent in
                    Toggle(isOn: Binding(
                        get: { agents.contains(agent) },
                        set: { on in
                            var next = agents
                            if on { next.insert(agent) } else { next.remove(agent) }
                            agents = next
                        }
                    )) {
                        AgentLabel(agent: agent)
                    }
                    .toggleStyle(.checkbox)
                    .help("Make this skill available to \(agent.name)")
                }
            }
            HStack {
                if !model.relevantAgents.isEmpty && model.relevantAgents.count < Agent.allCases.count {
                    Button(showAllAgents ? "Show Fewer Agents" : "Show All Agents") { showAllAgents.toggle() }
                        .buttonStyle(.link)
                }
                Spacer()
                Menu("Selection") {
                    Button("Select All Agents") { agents = Set(Agent.allCases) }
                    Button("Clear Selection") { agents = [] }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if let project = model.project {
                Picker("Use In", selection: $inProject) {
                    Text("All My Projects").tag(false)
                    Text(project.lastPathComponent).tag(true)
                }
            } else {
                Label("Available across your projects", systemImage: "folder")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            if !targets.isEmpty {
                AtlasDivider()
                VStack(alignment: .leading, spacing: AtlasSpace.s) {
                    if let linkedPlan, let place = destinations[linkedPlan.real.agent] {
                        Label("One copy goes in \(abbreviatedPath(place.deletingLastPathComponent())). The other \(linkedPlan.links.count == 1 ? "folder links" : "\(linkedPlan.links.count) folders link") to it.",
                              systemImage: "link")
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(plan, id: \.agent) { target in destinationRow(target) }
                }
            }
        }
    }

    private func destinationRow(_ target: InstallTarget) -> some View {
        let agent = target.agent
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: AtlasSpace.xs) {
                    Text("For")
                    AgentStrip(agents: target.serves)
                    Text(target.serves.map(\.name).joined(separator: ", ")).lineLimit(1)
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .help("Agents you chose that will load the skill from this folder")
                let additional = target.alsoReadBy.filter(model.relevantAgents.contains)
                if !additional.isEmpty {
                    Label("Also available to \(additional.map(\.name).joined(separator: ", "))", systemImage: "info.circle")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("These agents also look for skills in this folder.")
                }
                if let path = destinations[agent]?.path {
                    DisclosureGroup("Install Folder") {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                            .font(AtlasFont.mono)
                            .copyable(path)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(AtlasFont.caption)
                }
                if let failure = failures[agent] {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note = notes[agent] {
                    Label(note, systemImage: "info.circle")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Group {
                if linked.contains(agent) {
                    Label("Linked", systemImage: "link")
                        .help("This folder links to the shared copy.")
                } else if installed.contains(agent) {
                    Label("Installed", systemImage: "checkmark.circle")
                } else if existing.contains(agent) {
                    Label("Already Here", systemImage: "checkmark.circle")
                        .help("A skill with this name is already in this folder. Atlas won’t overwrite it.")
                } else if let linkedPlan, !installing {
                    if linkedPlan.real.agent == agent {
                        Label("Copy", systemImage: "folder")
                            .help("Atlas saves the shared copy in this folder.")
                    } else if linkedPlan.links.contains(where: { $0.agent == agent }) {
                        Label("Link", systemImage: "link")
                            .help("Atlas creates a link to the shared copy in this folder.")
                    }
                }
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .fixedSize()
        }
    }

    private func install() async {
        guard canSubmit else { return }
        installing = true
        error = nil
        failures = [:]
        defer { installing = false }
        if let location = request.reinstallLocation, let fingerprint = request.fingerprint {
            do {
                try await model.library.reinstall(location, reviewedFingerprint: fingerprint)
                await model.reload()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            return
        }
        notes = [:]
        var firstName: String?
        var firstTarget: String?
        // A retry after a partial failure links to the real copy made the first time.
        let anchor = installOneCopy && project == nil ? realCopy : nil
        let linkedPlan = anchor == nil ? linkedPlan : nil
        // The real copy first, so every other folder can link to it.
        let order = linkedPlan.map { [$0.real.agent] + $0.links.map(\.agent) } ?? pending
        for agent in order {
            let source = anchor ?? linkedPlan.flatMap { plan in
                installed.contains(plan.real.agent) ? firstName.map { (plan.real.agent, $0) } : nil
            }
            if let source, agent != source.agent {
                do {
                    try await model.library.linkInstall(name: source.name, from: source.agent, to: agent)
                    installed.insert(agent)
                    linked.insert(agent)
                    firstName = firstName ?? source.name
                    continue
                } catch {
                    // A link that can't be made shouldn't cost the agent the skill: it gets a copy instead.
                    notes[agent] = "Atlas couldn’t link this folder, so it installed a separate copy. \(error.localizedDescription)"
                }
            }
            do {
                let name: String
                switch request.source {
                case .folder(let folder):
                    name = try await model.library.install(folder: folder, agent: agent, project: project,
                                                           reviewedFingerprint: request.fingerprint)
                case .directory(let package):
                    name = try await model.library.install(package, agent: agent, project: project)
                case .staged(let staged):
                    name = try await model.library.install(staged, agent: agent, project: project)
                }
                installed.insert(agent)
                if linkedPlan?.real.agent == agent { realCopy = (agent, name) }
                firstName = firstName ?? name
                firstTarget = firstTarget ?? destinations[agent]?.standardizedFileURL.path
            } catch {
                notes[agent] = nil
                failures[agent] = error.localizedDescription
            }
        }
        guard let firstName else {
            error = failures.count == 1 ? failures.values.first : "Atlas couldn’t install this skill. See the folders above."
            return
        }
        // Every folder and link this install made, so none of them reads as a skill that appeared on its own.
        let created = installed.compactMap { destinations[$0]?.standardizedFileURL }
        model.noteAtlasInstall(locationIDs: created.map { $0.appending(path: "SKILL.md").path })
        await model.reload()
        let installedSkill = model.skills.first { skill in
            skill.locations.contains { $0.folder.standardizedFileURL.path == firstTarget }
        }
        model.installedSkillID = installedSkill?.id ?? firstName
        if let firstTarget, failures.isEmpty, let installedSkill,
           let fingerprint = request.fingerprint ?? installedSkill.locations.first(where: {
               $0.folder.standardizedFileURL.path == firstTarget
           })?.fingerprint {
            await model.recordInstall(
                folder: URL(fileURLWithPath: firstTarget),
                skillName: firstName,
                fingerprint: fingerprint,
                skillID: installedSkill.id,
                otherFolders: created.filter { $0.path != firstTarget }
            )
        }
        // Keep the sheet open when some folders failed, so the reasons stay visible.
        guard failures.isEmpty else { return }
        let reached = Set(plan.filter { installed.contains($0.agent) }.flatMap { $0.serves + $0.alsoReadBy })
        let running = await model.runningAgents(affecting: reached)
        if running.isEmpty, notes.isEmpty { dismiss() } else { finished = (reached, running, installedSkill?.id) }
    }

    // MARK: Security review

    enum SecurityState: Equatable {
        case checking
        case reviewed(SecurityReview)
        case failed(String)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.checking, .checking): true
            case let (.reviewed(a), .reviewed(b)): a.fingerprint == b.fingerprint && a.findings == b.findings
            case let (.failed(a), .failed(b)): a == b
            default: false
            }
        }
    }

    private var criticalCount: Int {
        if case .reviewed(let review) = security { review.count(.critical) } else { 0 }
    }

    /// The reviewed files stay readable while the sheet is open, except a download reviewed in memory.
    private var excerptFolder: URL? {
        switch request.source {
        case .folder(let folder): folder
        case .staged(let staged): staged.folder
        case .directory: nil
        }
    }

    private func reviewSecurity() async {
        do {
            let review: SecurityReview = switch request.source {
            case .folder(let folder): try await model.library.securityReview(folder: folder, checkFolderName: false)
            case .directory(let package): try await model.library.securityReview(package: package)
            case .staged(let staged): try await model.library.securityReview(folder: staged.folder, checkFolderName: false)
            }
            guard !Task.isCancelled else { return }
            // Directory packages are immutable in memory. Disk-backed previews must
            // still refer to the files listed when the sheet opened.
            if excerptFolder != nil, request.blocker == nil,
               request.fingerprint == nil || review.fingerprint != request.fingerprint {
                security = .failed("The files changed. Close this review and try again.")
                return
            }
            security = .reviewed(review)
            showingSecurity = review.findings.contains { $0.severity >= .warning }
        } catch {
            security = .failed(error.localizedDescription)
            showingSecurity = true
        }
    }

    private var securitySection: some View {
        DetailGroup(title: "Security Review", icon: "lock.shield") {
            switch security {
            case .checking:
                AtlasProgress("Reading the package files")
            case .failed(let message):
                Label("Atlas couldn’t review this package: \(message)", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Text("Installation requires a completed review.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            case .reviewed(let review):
                DisclosureGroup(isExpanded: $showingSecurity) {
                    SecurityReviewSummary(review: review, excerptFolder: excerptFolder, compact: true)
                        .padding(.top, AtlasSpace.s)
                } label: {
                    HStack(spacing: 6) {
                        SeverityBadge(severity: review.highestSeverity)
                        Text(review.findings.isEmpty ? "No issues found by these checks" : review.summary)
                            .font(AtlasFont.label)
                    }
                }
                if review.count(.critical) > 0 {
                    Text("\(action) asks you to confirm because of the critical findings.")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
        }
    }
}
