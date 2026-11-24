import AtlasCore
import SwiftUI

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
    @State private var destinations: [Agent: URL] = [:]
    @State private var installed: Set<Agent> = []
    @State private var failures: [Agent: String] = [:]

    private var project: URL? { inProject ? model.project : nil }

    private var agents: Set<Agent> {
        get { Set(storedAgents.split(separator: ",").compactMap { Agent(rawValue: String($0)) }) }
        nonmutating set { storedAgents = Agent.allCases.filter(newValue.contains).map(\.rawValue).joined(separator: ",") }
    }

    /// The fewest folders that reach the chosen agents, as planned by `Library.installTargets`.
    private var targets: [Agent] { plan.map(\.agent) }
    private var destinationKey: String { storedAgents + (project?.path ?? "") }

    private func exists(_ agent: Agent) -> Bool {
        guard let url = destinations[agent] else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private var pending: [Agent] { targets.filter { !installed.contains($0) && !exists($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 12) {
                PackageIcon(size: 43)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Install Skill").font(AtlasFont.heading).tracking(-0.5)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Text(request.manifest.name)
                        if let author = request.manifest.metadata["author"], !author.isEmpty {
                            Text("by \(author)").help("Author declared in SKILL.md")
                        } else if case .directory(let package) = request.source,
                                  let owner = package.page.pathComponents.dropFirst().first {
                            Text("by \(owner)").help("Owner of this skill’s source on Skills.sh")
                        }
                    }
                    .foregroundStyle(AtlasColor.muted)
                }
            }
            ViewThatFits(in: .vertical) {
                review.fixedSize(horizontal: false, vertical: true)
                ScrollView { review }
            }
            .frame(maxHeight: 370)
            AtlasDivider()
            HStack {
                if installing { ProgressView("Installing…").controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                .buttonStyle(AtlasButtonStyle())
                .keyboardShortcut(.cancelAction)
                .disabled(installing)
                Button(pending.count > 1 ? "Install in \(pending.count) Folders" : "Install") {
                    if criticalCount > 0 { confirmCritical = true } else { Task { await install() } }
                }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(installing || pending.isEmpty || request.manifest.warning != nil || request.blocker != nil
                              || security == .checking)
                    .help(security == .checking ? "Atlas is reviewing the package. Install is available when it finishes."
                          : pending.isEmpty ? "Choose at least one agent that doesn’t have this skill yet"
                          : "Copy the skill into \(pending.count == 1 ? "1 folder" : "\(pending.count) folders")")
            }
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .tint(AtlasColor.ink)
        .padding(24)
        .frame(width: 490)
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
        .alert("Install Despite Critical Findings?", isPresented: $confirmCritical) {
            Button("Cancel", role: .cancel) {}
            Button("Install Anyway", role: .destructive) { Task { await install() } }
        } message: {
            Text("Atlas found \(criticalCount) critical \(criticalCount == 1 ? "pattern" : "patterns") in this skill. Read the findings and the files they point to before an agent uses it.")
        }
        .task(id: destinationKey) {
            error = nil
            let planned = await model.library.installTargets(for: agents, project: project)
            var paths: [Agent: URL] = [:]
            for target in planned {
                paths[target.agent] = await model.library.destination(for: request.manifest.name, agent: target.agent, project: project)
            }
            guard !Task.isCancelled else { return }
            plan = planned
            destinations = paths
            installed = []
            failures = [:]
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 15) {
            if !request.manifest.description.isEmpty {
                Text(request.manifest.description).lineLimit(4).foregroundStyle(AtlasColor.muted)
            }
            if case .directory(let package) = request.source {
                Link(destination: package.page) {
                    Label(package.page.path.dropFirst(), systemImage: "arrow.up.right.square")
                        .font(AtlasFont.metadata)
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
            installationLocation.disabled(installing)
            if let blocker = request.blocker {
                Label(blocker, systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            let files = request.entries.filter { $0.kind != .directory }
            if !files.isEmpty {
                DisclosureGroup("Package Files (\(files.count))", isExpanded: $showingFiles) {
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

    @State private var showAllAgents = false

    /// Installed agents and agents already selected, unless the person asks for all of them.
    private var listedAgents: [Agent] {
        if showAllAgents || model.relevantAgents.isEmpty { return Agent.allCases }
        let relevant = Set(model.relevantAgents).union(agents)
        return Agent.allCases.filter(relevant.contains)
    }

    private var installationLocation: some View {
        DetailGroup(title: "Install For", icon: "person.2") {
            HStack {
                Text("\(agents.count) of \(Agent.allCases.count) agents")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                Spacer()
                Toggle("All Agents", isOn: Binding(
                    get: { agents.count == Agent.allCases.count },
                    set: { agents = $0 ? Set(Agent.allCases) : [.codex] }
                ))
                .toggleStyle(.checkbox)
                .help("Install for every agent Atlas supports")
                Toggle("Show All", isOn: $showAllAgents)
                    .toggleStyle(.checkbox)
                    .help("Show agents that aren’t installed on this Mac")
            }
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
                        AgentLabel(agent: agent, logoSize: 14)
                    }
                    .toggleStyle(.checkbox)
                    .help("Make this skill available to \(agent.name)")
                }
            }
            Picker("Install In", selection: $inProject) {
                Text("Personal").tag(false)
                if let project = model.project { Text(project.lastPathComponent).tag(true) }
            }
            .help("Personal installs work in every project. A project install only applies inside that folder.")
            if !targets.isEmpty {
                AtlasDivider()
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(plan, id: \.agent) { target in destinationRow(target) }
                }
            }
        }
    }

    private func destinationRow(_ target: InstallTarget) -> some View {
        let agent = target.agent
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(destinations[agent].map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "…")
                    .font(AtlasFont.metadata)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 5) {
                    Text("For")
                    AgentStrip(agents: target.serves, size: 11)
                    Text(target.serves.map(\.name).joined(separator: ", ")).lineLimit(1)
                }
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
                .help("Agents you chose that will load the skill from this folder")
                if !target.alsoReadBy.isEmpty {
                    Label("Also read by \(target.alsoReadBy.map(\.name).joined(separator: ", "))", systemImage: "info.circle")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("These agents read this folder too, so they’ll also load the skill.")
                }
                if let failure = failures[agent] {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Group {
                if installed.contains(agent) {
                    Label("Installed", systemImage: "checkmark.circle")
                } else if exists(agent) {
                    Label("Already here", systemImage: "checkmark.circle")
                        .help("A skill with this name is already in this folder. Atlas won’t overwrite it.")
                }
            }
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .fixedSize()
        }
    }

    private func install() async {
        guard !installing else { return }
        installing = true
        error = nil
        failures = [:]
        defer { installing = false }
        var firstName: String?
        var firstTarget: String?
        for agent in pending {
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
                firstName = firstName ?? name
                firstTarget = firstTarget ?? destinations[agent]?.standardizedFileURL.path
            } catch {
                failures[agent] = error.localizedDescription
            }
        }
        guard let firstName else {
            error = failures.count == 1 ? failures.values.first : "Atlas couldn’t install this skill. See the folders above."
            return
        }
        await model.reload()
        model.installedSkillID = model.skills.first { skill in
            skill.locations.contains { $0.folder.standardizedFileURL.path == firstTarget }
        }?.id ?? firstName
        // Keep the sheet open when some folders failed, so the reasons stay visible.
        if failures.isEmpty { dismiss() }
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
                ProgressView("Reading the package files").controlSize(.small)
            case .failed(let message):
                Label("Atlas couldn’t review this package: \(message)", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Text("You can still install it. Read its files first.")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            case .reviewed(let review):
                DisclosureGroup(isExpanded: $showingSecurity) {
                    SecurityReviewSummary(review: review, excerptFolder: excerptFolder, compact: true)
                        .padding(.top, 8)
                } label: {
                    HStack(spacing: 6) {
                        SeverityBadge(severity: review.highestSeverity)
                        Text(review.findings.isEmpty ? "No issues found by these checks" : review.summary)
                            .font(AtlasFont.label)
                    }
                }
                if review.count(.critical) > 0 {
                    Text("Install asks you to confirm because of the critical findings.")
                        .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
        }
    }
}
