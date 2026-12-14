import AppKit
import AtlasCore
import SwiftUI

/// One GitHub client for the app, so its response cache and rate-limit state are shared.
enum RemoteAccess {
    static let token = KeychainGitHubToken()
    static let client = GitHubClient(
        tokens: token,
        cacheDirectory: URL.applicationSupportDirectory.appending(path: "Skills Atlas/github-cache", directoryHint: .isDirectory)
    )
}

/// Update state shared across visits to the Updates screen, so a check isn't lost when the
/// person looks at a skill and comes back. It goes online only from Check for Updates, or once a
/// day while Atlas is open when the person turns on Check Daily.
@MainActor
@Observable
final class UpdatesStore {
    static let shared = UpdatesStore()

    private(set) var candidates: [UpdateCandidate] = []
    /// Copies installed from a website's skills index. Checked and updated beside the GitHub ones.
    private(set) var websiteCandidates: [WellKnownUpdateCandidate] = []
    var hasCandidates: Bool { !candidates.isEmpty || !websiteCandidates.isEmpty }
    private var candidateVersion: Int?
    private var candidateProject: URL?
    var loadedCandidates: Bool { candidateVersion != nil }

    func matchesLibrary(_ model: LibraryModel) -> Bool {
        candidateVersion == model.skillsVersion && candidateProject == model.project
    }

    private(set) var statuses: [String: UpdateStatus] = [:]
    private(set) var websiteStatuses: [String: WellKnownUpdateStatus] = [:]
    /// Fingerprints installed by Atlas since the last check, keyed by copy ID.
    private var updated: [String: String] = [:]
    private(set) var checking = false
    private(set) var checkedAt: Date?
    private(set) var rateLimit: GitHubRateLimit?
    private(set) var hasToken = false
    var error: String?
    /// The update under review in the sheet.
    var reviewing: ReviewedUpdate?

    static let dailyKey = "checkSkillUpdatesDaily"
    static let lastCheckKey = "lastSkillUpdateCheck"
    /// Off until the person turns it on: a daily check contacts GitHub without a click.
    var checksDaily = UserDefaults.standard.bool(forKey: UpdatesStore.dailyKey) {
        didSet { UserDefaults.standard.set(checksDaily, forKey: Self.dailyKey) }
    }

    /// Runs a check when Check Daily is on and the last one, manual or automatic, is a day old.
    func checkIfDue(_ model: LibraryModel) async {
        guard checksDaily, !checking, model.hasLoaded else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date
        if let last, Date().timeIntervalSince(last) < 24 * 60 * 60 { return }
        await loadCandidates(model)
        await check()
        publishOutdated(to: model)
    }

    func loadCandidates(_ model: LibraryModel) async {
        let version = model.skillsVersion
        let project = model.project
        let candidates = await model.library.updateCandidates(in: model.skills, project: project)
        let taken = Set(candidates.map(\.id))
        let websites = await model.library.wellKnownUpdateCandidates(in: model.skills, project: project).filter { !taken.contains($0.id) }
        guard !Task.isCancelled, version == model.skillsVersion, project == model.project else { return }
        self.candidates = candidates
        websiteCandidates = websites
        candidateVersion = version
        candidateProject = project
        refreshTokenState()
        publishOutdated(to: model)
    }

    func refreshTokenState() {
        hasToken = RemoteAccess.token.isSaved
    }

    /// One GitHub request per repository and one request per website. Called from Check for Updates,
    /// or by `checkIfDue`.
    func check() async {
        guard !checking, hasCandidates else { return }
        checking = true
        error = nil
        defer { checking = false }
        if !candidates.isEmpty {
            let (results, upstream) = await UpdateChecker(client: RemoteAccess.client).checkForChanges(candidates)
            UpstreamChangesModel.shared.apply(upstream)
            statuses = Dictionary(results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            rateLimit = await RemoteAccess.client.rateLimit
        } else {
            statuses = [:]
        }
        let websites = await WellKnownUpdateChecker().check(websiteCandidates)
        websiteStatuses = Dictionary(websites.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        updated = [:]
        checkedAt = Date()
        UserDefaults.standard.set(checkedAt, forKey: Self.lastCheckKey)
    }

    func plan(_ status: UpdateStatus) async throws -> UpdatePlan {
        do {
            let plan = try await UpdateChecker(client: RemoteAccess.client).plan(status)
            rateLimit = await RemoteAccess.client.rateLimit
            return plan
        } catch {
            rateLimit = await RemoteAccess.client.rateLimit
            throw error
        }
    }

    func plan(_ status: WellKnownUpdateStatus) async throws -> WellKnownUpdatePlan {
        try await WellKnownUpdateChecker().plan(status)
    }

    /// Downloads the new version of either kind of copy and compares it with the current one.
    func reviewedPlan(for entry: UpdateEntry) async throws -> ReviewedUpdate {
        switch entry.source {
        case .github(_, let status?): .github(try await plan(status))
        case .website(_, let status?): .website(try await plan(status))
        default: throw NoNewerVersion()
        }
    }

    func markUpdated(_ update: ReviewedUpdate) { updated[update.location.id] = update.staged.fingerprint }

    func wasUpdated(_ location: SkillLocation) -> Bool {
        guard let installed = updated[location.id] else { return false }
        return installed == location.fingerprint
    }

    func status(for candidate: UpdateCandidate) -> UpdateStatus? {
        guard let status = statuses[candidate.id],
              status.candidate.location == candidate.location,
              status.candidate.reference == candidate.reference,
              status.candidate.pathKnown == candidate.pathKnown,
              status.candidate.recordedTree == candidate.recordedTree,
              status.candidate.installedFingerprint == candidate.installedFingerprint,
              status.candidate.lockEntry == candidate.lockEntry else { return nil }
        return status
    }

    func websiteStatus(for candidate: WellKnownUpdateCandidate) -> WellKnownUpdateStatus? {
        guard let status = websiteStatuses[candidate.id], status.candidate == candidate else { return nil }
        return status
    }

    /// Every copy Atlas can check, GitHub ones first, with the result of the last check.
    var entries: [UpdateEntry] {
        candidates.map { UpdateEntry(source: .github($0, status(for: $0)), wasUpdated: wasUpdated($0.location)) }
            + websiteCandidates.map { UpdateEntry(source: .website($0, websiteStatus(for: $0)), wasUpdated: wasUpdated($0.location)) }
    }

    /// Tells Health which skills have a newer version, from the last check minus copies updated since.
    func publishOutdated(to model: LibraryModel) {
        let copies = Dictionary(availableUpdates.map { ($0.id, $0.location) }, uniquingKeysWith: { first, _ in first })
        let ids = Set(model.skills.filter { $0.locations.contains { copies[$0.id] == $0 } }.map(\.id))
        guard ids != model.outdatedSkillIDs else { return }
        model.outdatedSkillIDs = ids
        model.refreshHealth()
    }

    var availableUpdates: [UpdateEntry] {
        entries.filter { !$0.wasUpdated && $0.state == .updateAvailable }
    }

    /// What Update All Without Local Changes installs: updates for copies known to be unedited.
    var updatesWithoutLocalChanges: [UpdateEntry] {
        availableUpdates.filter(\.isUpdateWithoutLocalChanges)
    }

    var isRateLimited: Bool { rateLimit?.remaining == 0 }

    #if DEBUG
    /// Snapshot runs check one repository only, to stay far below GitHub's anonymous limit.
    func checkFirstRepositoryForSnapshot() async {
        guard let first = candidates.first else { return }
        let all = candidates
        candidates = all.filter { $0.reference.owner == first.reference.owner && $0.reference.repo == first.reference.repo }
        await check()
        candidates = all
    }
    #endif
}

private struct NoNewerVersion: LocalizedError {
    var errorDescription: String? { "There’s no newer version to download." }
}

/// One row of the Updates screen: a copy from GitHub or from a website, with its last check.
struct UpdateEntry: Identifiable {
    enum Source {
        case github(UpdateCandidate, UpdateStatus?)
        case website(WellKnownUpdateCandidate, WellKnownUpdateStatus?)
    }

    let source: Source
    let wasUpdated: Bool

    var id: String { location.id }

    var location: SkillLocation {
        switch source {
        case .github(let candidate, _): candidate.location
        case .website(let candidate, _): candidate.location
        }
    }

    /// Nil before the first check.
    var state: UpdateStatus.State? {
        switch source {
        case .github(_, let status): status?.state
        case .website(_, let status):
            switch status?.state {
            case .upToDate?: .upToDate
            case .updateAvailable?: .updateAvailable
            case .notFound?: .notFound
            case .failed(let reason)?: .failed(reason)
            case nil: nil
            }
        }
    }

    /// From the last check, or before one, only what's cheap to know offline: an Atlas receipt whose
    /// fingerprint differs.
    var localModifications: LocalModificationState {
        switch source {
        case .github(_, let status?): return status.localModifications
        case .website(_, let status?): return status.localModifications
        default:
            let installed: String?
            switch source {
            case .github(let candidate, _): installed = candidate.installedFingerprint
            case .website(let candidate, _): installed = candidate.installedFingerprint
            }
            guard let installed, let current = location.fingerprint else { return .unmodified }
            return installed == current ? .unmodified : .modified
        }
    }

    var isPinned: Bool {
        if case .pinned? = state { return true }
        return false
    }

    var isUpdateWithoutLocalChanges: Bool {
        switch source {
        case .github(_, let status): status?.isUpdateWithoutLocalChanges ?? false
        case .website(_, let status): status?.isUpdateWithoutLocalChanges ?? false
        }
    }

    var isGitHubCLI: Bool {
        if case .github(let candidate, _) = source { candidate.gitHubCLI != nil } else { false }
    }

    var sourceLine: String {
        switch source {
        case .github(let candidate, _):
            "\(candidate.reference.owner)/\(candidate.reference.repo) · \(InstructionView.shortPath(candidate.location))"
        case .website(let candidate, _):
            "\(candidate.siteName) · \(InstructionView.shortPath(candidate.location))"
        }
    }

    var sourceHelp: String {
        switch source {
        case .github(let candidate, _):
            guard !candidate.reference.path.isEmpty else { return candidate.location.folder.path }
            let installer = candidate.lockEntry != nil ? ", installed with the Skills CLI"
                : candidate.gitHubCLI != nil ? ", installed with GitHub CLI" : ""
            return "\(candidate.reference.path) in \(candidate.reference.owner)/\(candidate.reference.repo)\(installer)"
        case .website(let candidate, _):
            return "\(candidate.sourceName) on \(candidate.siteName)" + (candidate.lockEntry != nil ? ", installed with the Skills CLI" : "")
        }
    }

    var notFoundHelp: String {
        switch source {
        case .github(_, let status): "The repository no longer has this skill at \(status?.remotePath ?? "the recorded folder")"
        case .website(let candidate, _): "\(candidate.siteName) no longer lists this skill"
        }
    }
}

/// Update checks for skills with a known GitHub or website source.
struct UpdatesView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void
    @State private var store = UpdatesStore.shared
    @State private var preparing: String?
    @State private var showingToken = false
    @State private var batch: BatchSelection?

    private struct CandidateKey: Equatable {
        let skillsVersion: Int
        let project: URL?
    }

    private var candidateKey: CandidateKey {
        CandidateKey(skillsVersion: model.skillsVersion, project: model.project)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                header
                if let error = store.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if store.isRateLimited { rateLimitNotice }
                if !store.statuses.isEmpty { totals }
                if !store.hasCandidates {
                    if store.loadedCandidates {
                        ContentUnavailableView {
                            Label("No Skills to Check", systemImage: "arrow.down.circle")
                        } description: {
                            Text("Skills you install from GitHub, Skills.sh or a website show up here.")
                        }
                        .frame(maxWidth: .infinity, minHeight: 280)
                    }
                } else {
                    list
                }
                UpstreamChangesSection(model: model)
            }
            .frame(maxWidth: AtlasSpace.pageWidth, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
            .atlasPageEnd()
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        .task(id: candidateKey) { await store.loadCandidates(model) }
        .sheet(item: Binding(get: { store.reviewing.map(PlanBox.init) }, set: { if $0 == nil { store.reviewing = nil } })) { box in
            UpdateReviewSheet(plan: box.plan, model: model, store: store)
        }
        .sheet(isPresented: $showingToken) { GitHubTokenSheet(store: store) }
        .sheet(item: $batch) { selection in
            BatchUpdateSheet(entries: selection.entries, model: model, store: store)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Updates").atlasTitle().accessibilityAddTraits(.isHeader)
                    .infoTip("Atlas checks skills installed from GitHub or from a website, through Discover or the Skills CLI. It never replaces your edits without asking.")
                Text(subtitle)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(limitHelp)
            }
            Spacer()
            Toggle("Check Daily", isOn: $store.checksDaily)
                .toggleStyle(.checkbox)
                .help("Check for updates once a day while Atlas is open. You choose which updates to install.")
            Button("GitHub Token…") { showingToken = true }
                .help(store.hasToken ? "A GitHub token is saved in your Keychain" : "Add an optional token to raise GitHub’s request limit")
            Button { Task { await store.check(); store.publishOutdated(to: model) } } label: {
                Label(store.checking ? "Checking" : "Check for Updates", systemImage: "arrow.down.circle")
            }
            .buttonStyle(AtlasButtonStyle(prominent: true))
            .disabled(store.checking || !store.hasCandidates)
            .help("Check GitHub and websites for newer versions of these skills.")
        }
        .buttonStyle(AtlasButtonStyle())
    }

    private var subtitle: String {
        guard let checkedAt = store.checkedAt else {
            return store.checksDaily
                ? "Checks once a day"
                : "Not checked yet"
        }
        return "Checked \(checkedAt.formatted(date: .omitted, time: .shortened))"
    }

    /// How much of GitHub's hourly limit is left, on hover.
    private var limitHelp: String {
        guard store.checkedAt != nil, let limit = store.rateLimit else { return "" }
        return "\(limit.remaining) of \(limit.limit) GitHub requests left, resets at \(limit.reset.formatted(date: .omitted, time: .shortened))"
    }

    private var rateLimitNotice: some View {
        HStack(spacing: 12) {
            Label(store.rateLimit.map { "GitHub’s request limit is used up until \($0.reset.formatted(date: .omitted, time: .shortened))." }
                  ?? "GitHub’s request limit is used up.", systemImage: "hourglass")
            Spacer(minLength: 0)
            if !store.hasToken {
                Button("Add GitHub Token…") { showingToken = true }
                    .buttonStyle(AtlasButtonStyle())
                    .help("A token raises the limit from 60 to 5,000 requests an hour")
            }
        }
        .padding(AtlasSpace.m)
        .atlasCallout()
    }

    private var totals: some View {
        let entries = store.entries
        let updated = entries.count { $0.wasUpdated }
        let checked = entries.filter { !$0.wasUpdated && $0.state != nil }
        let available = checked.count { $0.state == .updateAvailable }
        let current = checked.count { $0.state == .upToDate } + updated
        let edited = checked.count { $0.localModifications == .modified }
        let failed = checked.count { if case .failed? = $0.state { true } else { $0.state == .notFound } }
        return HStack(spacing: AtlasSpace.s) {
            metric("Update Available", available, "A newer version is available")
            metric("Up to Date", current, "Matches the latest version")
            metric("Local Changes", edited, "Edited after install. Updating asks what to keep.")
            metric("Can’t Check", failed, "The source couldn’t be reached or the skill moved")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ title: String, _ value: Int, _ help: String) -> some View {
        AtlasStatTile(value: value) { Text(title).lineLimit(1) }
            .help(help)
    }

    private var sortedEntries: [UpdateEntry] {
        func rank(_ entry: UpdateEntry) -> Int {
            guard let state = entry.state, !entry.wasUpdated else { return 3 }
            switch state {
            case .updateAvailable: return 0
            case .failed, .notFound: return 1
            case .upToDate, .pinned: return 2
            }
        }
        return store.entries.enumerated().sorted { a, b in
            let left = rank(a.element), right = rank(b.element)
            return left == right ? a.offset < b.offset : left < right
        }.map(\.element)
    }

    private var list: some View {
        let updates = store.updatesWithoutLocalChanges
        let candidates = sortedEntries
        return AtlasCard {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(candidates.count == 1 ? "1 Skill With a Known Source" : "\(candidates.count) Skills With a Known Source")
                        .font(AtlasFont.section)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Update All Without Local Changes…") { batch = BatchSelection(entries: updates) }
                        .buttonStyle(AtlasButtonStyle())
                        .disabled(store.checking || preparing != nil || updates.isEmpty)
                        .help("Review and install every available update for copies you haven’t edited")
                }
                .padding(.horizontal, AtlasSpace.l)
                .padding(.vertical, AtlasSpace.s)
                ForEach(candidates) { entry in
                    row(entry)
                    if entry.id != candidates.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                }
            }
        }
    }

    private func row(_ entry: UpdateEntry) -> some View {
        let updated = entry.wasUpdated
        let local = entry.localModifications
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.location.manifest.name).font(AtlasFont.rowTitle).lineLimit(1)
                Text(entry.sourceLine)
                    .font(AtlasFont.mono)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(entry.sourceHelp)
                if !updated, case .failed(let reason)? = entry.state {
                    Text(reason)
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if !updated, local != .unmodified, !entry.isPinned {
                tag(local == .modified ? "Local Changes" : entry.isGitHubCLI ? "Edits Unknown" : "No Install Record",
                    help: local == .modified ? "Edited after install. Updating asks what to keep."
                        : "Atlas can’t tell whether you edited this copy. It asks before updating.")
            }
            stateLabel(entry)
            if !updated, entry.state == .updateAvailable {
                let isPreparing = preparing == entry.id
                ZStack {
                    Button("Review Update…") { Task { await review(entry) } }
                        .buttonStyle(AtlasButtonStyle())
                        .disabled(preparing != nil)
                        .opacity(isPreparing ? 0 : 1)
                        .accessibilityHidden(isPreparing)
                        .accessibilityLabel("Review update for \(entry.location.manifest.name)")
                    if isPreparing {
                        ProgressView().controlSize(.small).accessibilityLabel("Downloading \(entry.location.manifest.name)")
                    }
                }
                .fixedSize()
            }
            Button {
                if let skill = model.skills.first(where: { $0.locations.contains { $0.id == entry.id } }) { openSkill(skill.id) }
            } label: {
                Label("Open in Library", systemImage: "arrow.up.forward").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Open \(entry.location.manifest.name) in Library")
            .accessibilityLabel("Open \(entry.location.manifest.name) in Library")
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    private func tag(_ text: String, help: String) -> some View {
        Text(text)
            .font(AtlasFont.caption)
            .foregroundStyle(AtlasColor.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(AtlasColor.fill, in: Capsule())
            .fixedSize()
            .help(help)
    }

    @ViewBuilder
    private func stateLabel(_ entry: UpdateEntry) -> some View {
        Group {
            if entry.wasUpdated {
                Label("Updated", systemImage: "checkmark.circle.fill")
            } else if let state = entry.state {
                switch state {
                case .upToDate: Label("Up to Date", systemImage: "checkmark.circle")
                case .updateAvailable:
                    Label("Update Available", systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(AtlasColor.canvas)
                case .notFound:
                    Label("Not Found", systemImage: "questionmark.circle")
                        .help(entry.notFoundHelp)
                case .failed: Label("Can’t Check", systemImage: "exclamationmark.triangle")
                case .pinned(let ref):
                    Label("Pinned to \(ref)", systemImage: "pin")
                        .help("Installed with gh skill install --pin, so Atlas doesn’t check it for updates")
                }
            } else {
                Label("Not Checked", systemImage: "circle.dashed")
            }
        }
        .font(AtlasFont.caption)
        .foregroundStyle(AtlasColor.muted)
        // A pill per status, so the column reads as states rather than loose text. Only an
        // available update is filled with ink: it's the one that asks for action.
        .padding(.leading, 7)
        .padding(.trailing, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(!entry.wasUpdated && entry.state == .updateAvailable ? AtlasColor.ink : AtlasColor.fill))
        .fixedSize()
    }

    private func review(_ entry: UpdateEntry) async {
        preparing = entry.id
        store.error = nil
        defer { preparing = nil }
        do { store.reviewing = try await store.reviewedPlan(for: entry) }
        catch { store.error = error.localizedDescription }
    }

    private struct PlanBox: Identifiable {
        let plan: ReviewedUpdate
        var id: String { plan.location.id }
    }

    private struct BatchSelection: Identifiable {
        let id = UUID()
        let entries: [UpdateEntry]
    }
}

/// Shows exactly what an update changes, then applies the person's decision.
private struct UpdateReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let plan: ReviewedUpdate
    let model: LibraryModel
    let store: UpdatesStore
    @State private var decision: UpdateDecision
    @State private var working = false
    @State private var error: String?
    /// Set when the update is applied but the Skills CLI lock couldn’t be updated.
    @State private var lockNote: String?
    /// Set when the update is applied while agents that read it are running.
    @State private var restart: (agents: Set<Agent>, running: [RunningAgent])?
    /// Set when the update is applied to a gh copy that gh no longer recognises.
    @State private var lostGitHubCLI = false
    private var applied: Bool { lockNote != nil || restart != nil || lostGitHubCLI }

    init(plan: ReviewedUpdate, model: LibraryModel, store: UpdatesStore) {
        self.plan = plan
        self.model = model
        self.store = store
        _decision = State(initialValue: plan.decisionPreservingLocalChanges)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                PackageIcon(size: 43)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review Update").atlasHeading().accessibilityAddTraits(.isHeader)
                    Text(headline).foregroundStyle(AtlasColor.muted).lineLimit(1).truncationMode(.middle)
                }
            }
            Text(InstructionView.shortPath(plan.location))
                .font(AtlasFont.metadata)
                .foregroundStyle(AtlasColor.muted)
                .copyable(plan.location.folder.path)
            PackageDifferenceView(difference: plan.difference)
                .frame(maxHeight: .infinity, alignment: .top)
            if plan.requiresDecision { decisions }
            if plan.dropsGitHubCLIMetadata, !applied {
                Label("gh won’t recognise this copy after the update, because Atlas can’t edit its metadata. Atlas will manage its updates from now on.",
                      systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.label)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
            if let lockNote {
                Label("Updated. " + lockNote, systemImage: "info.circle").fixedSize(horizontal: false, vertical: true)
            } else if restart != nil || lostGitHubCLI {
                Label("Updated.", systemImage: "checkmark.circle.fill")
            }
            if lostGitHubCLI {
                Label("gh no longer recognises this copy. Atlas manages its updates from now on.", systemImage: "info.circle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let restart {
                RestartReminder(agents: restart.agents, model: model, known: restart.running)
            }
            AtlasDivider()
            HStack {
                Text("You can restore the previous copy from Versions after updating.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                Spacer()
                if working { AtlasProgress("Updating") }
                Button(applied ? "Close" : "Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(applyTitle) { apply() }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(applied || (plan.requiresDecision && decision == .update))
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(working)
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 820, height: (plan.requiresDecision ? 680 : 600) + (plan.dropsGitHubCLIMetadata ? 50 : 0))
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(working)
        .onDisappear { plan.staged.discard() }
    }

    private var headline: String {
        var parts = [plan.location.manifest.name]
        parts.append(plan.sourceName)
        let old = plan.location.manifest.version, new = plan.staged.manifest.version
        if let new, old != new { parts.append("Version \(old ?? "unknown") → \(new)") }
        if let commit = plan.staged.provenance.commit { parts.append("Commit \(commit.prefix(7))") }
        return parts.joined(separator: " · ")
    }

    private var applyTitle: String {
        switch decision {
        case .update: "Update"
        case .overwriteLocalChanges: "Overwrite and Update"
        case .keepBoth: "Keep Both and Update"
        }
    }

    private var decisions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(plan.localModifications == .modified
                  ? "This copy has local changes. Choose what happens to them."
                  : "Atlas can’t tell whether this copy has local changes. Choose what happens to it.",
                  systemImage: "exclamationmark.triangle")
                .font(AtlasFont.label)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                option(.update, "Update", "Only for copies without local changes.")
                option(.overwriteLocalChanges, "Overwrite Local Changes", "Back up your copy, then replace it.")
                option(.keepBoth, "Keep Both", "Keep your copy as a permanent backup, then replace it.")
            }
        }
    }

    private func option(_ value: UpdateDecision, _ title: String, _ detail: String) -> some View {
        let enabled = value != .update
        let chosen = decision == value
        let shape = RoundedRectangle(cornerRadius: AtlasRadius.row, style: .continuous)
        return Button { decision = value } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(chosen ? AtlasColor.ink : AtlasColor.muted)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(AtlasFont.label)
                    Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(AtlasSpace.m)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(chosen ? AtlasColor.fill : AtlasColor.canvas, in: shape)
            .overlay(shape.strokeBorder(chosen ? AtlasColor.focus : AtlasColor.border))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .fixedSize(horizontal: false, vertical: true)
    }

    private func apply() {
        guard !working, !(plan.requiresDecision && decision == .update) else { return }
        working = true
        error = nil
        let decision = decision
        Task {
            defer { working = false }
            do {
                // Every agent that reads this copy, through links too: an update replaces it for all of them.
                let agents = model.agents(reading: [plan.location.resolvedFolder])
                let outcome = try await model.library.applyUpdate(plan, decision: decision)
                store.markUpdated(plan)
                await model.reload()
                store.publishOutdated(to: model)
                let running = await model.runningAgents(affecting: agents)
                if !running.isEmpty { restart = (agents, running) }
                lostGitHubCLI = outcome.droppedGitHubCLIMetadata
                if case .skipped = outcome.lock { lockNote = outcome.lock.note } else if running.isEmpty && !lostGitHubCLI { dismiss() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Reviews all available updates together and keeps a permanent backup of any potentially edited copy.
private struct BatchUpdateSheet: View {
    @Environment(\.dismiss) private var dismiss
    let entries: [UpdateEntry]
    let model: LibraryModel
    let store: UpdatesStore

    private enum Phase { case preparing, ready, applying, done }
    @State private var phase = Phase.preparing
    @State private var plans: [ReviewedUpdate] = []
    @State private var skipped: [(name: String, reason: String)] = []
    @State private var results: [String: String] = [:]
    @State private var failures: [String: String] = [:]
    @State private var expanded: String?
    /// Agents that read the updated copies, for the restart reminder.
    @State private var updatedAgents: Set<Agent> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Update All").atlasHeading().accessibilityAddTraits(.isHeader)
                Text(summary)
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plans, id: \.location.id) { plan in planRow(plan) }
                    if phase == .preparing { AtlasProgress("Downloading updates") }
                    if !skipped.isEmpty {
                        DetailGroup(title: "Couldn’t Prepare", icon: "exclamationmark.triangle") {
                            ForEach(Array(skipped.enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(AtlasFont.rowTitle)
                                    Text(item.reason).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    if phase == .done, !results.isEmpty {
                        RestartReminder(agents: updatedAgents, model: model)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            AtlasDivider()
            HStack {
                if phase == .applying {
                    AtlasProgress("Updating \(min(results.count + failures.count + 1, plans.count)) of \(plans.count)")
                }
                Spacer()
                if phase == .done {
                    Button("Done") { dismiss() }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(phase == .applying)
                    Button(plans.count == 1 ? "Update 1 Skill" : "Update \(plans.count) Skills") { Task { await apply() } }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                        .disabled(phase != .ready || plans.isEmpty)
                }
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 820, height: 620)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(phase == .applying)
        .task { await prepare() }
        .onDisappear { for plan in plans { plan.staged.discard() } }
    }

    private var summary: String {
        switch phase {
        case .preparing:
            "Downloading \(min(plans.count + skipped.count + 1, entries.count)) of \(entries.count) to show what changes"
        case .ready, .applying:
            "Every copy is backed up first."
        case .done:
            "\(results.count) updated · \(failures.count + skipped.count) couldn’t update"
        }
    }

    private func planRow(_ plan: ReviewedUpdate) -> some View {
        let id = plan.location.id
        let isExpanded = expanded == id
        return AtlasCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(plan.location.manifest.name).font(AtlasFont.rowTitle)
                        HStack(spacing: 0) {
                            DiffSummary(difference: plan.difference)
                            Text(" · " + InstructionView.shortPath(plan.location))
                                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if let result = results[id] {
                        Label(result, systemImage: "checkmark.circle").font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    } else if plan.requiresDecision && failures[id] == nil {
                        Label("Permanent backup", systemImage: "archivebox")
                            .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    }
                    Button(isExpanded ? "Hide Changes" : "Show Changes") { expanded = isExpanded ? nil : id }
                        .buttonStyle(AtlasButtonStyle())
                }
                if plan.dropsGitHubCLIMetadata, results[id] == nil {
                    Label("gh won’t recognise this copy after the update, because Atlas can’t edit its metadata. Atlas will manage its updates from now on.",
                          systemImage: "exclamationmark.triangle").font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let failure = failures[id] {
                    Label(failure, systemImage: "exclamationmark.triangle").font(AtlasFont.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isExpanded {
                    PackageDifferenceView(difference: plan.difference).frame(height: 320)
                }
            }
            .padding(AtlasSpace.l)
        }
    }

    private func prepare() async {
        var rateLimitError: GitHubRateLimitError?
        for entry in entries {
            guard !Task.isCancelled else { return }
            let name = entry.location.manifest.name
            if let rateLimitError {
                skipped.append((name, rateLimitError.localizedDescription))
                continue
            }
            do {
                let plan = try await store.reviewedPlan(for: entry)
                try Task.checkCancellation()
                plans.append(plan)
            } catch {
                guard !Task.isCancelled else { return }
                skipped.append((name, error.localizedDescription))
                rateLimitError = error as? GitHubRateLimitError
            }
        }
        phase = plans.isEmpty ? .done : .ready
    }

    private func apply() async {
        guard phase == .ready else { return }
        phase = .applying
        var agents: Set<Agent> = []
        for plan in plans {
            let readers = model.agents(reading: [plan.location.resolvedFolder])
            do {
                let outcome = try await model.library.applyUpdate(plan, decision: plan.decisionPreservingLocalChanges)
                store.markUpdated(plan)
                agents.formUnion(readers)
                var result = "Updated"
                if outcome.droppedGitHubCLIMetadata { result += ". gh no longer recognises this copy, and Atlas manages its updates" }
                if case .skipped = outcome.lock, let note = outcome.lock.note { result += ". " + note }
                results[plan.location.id] = result
            } catch {
                failures[plan.location.id] = error.localizedDescription
            }
        }
        updatedAgents = agents
        await model.reload()
        store.publishOutdated(to: model)
        phase = .done
    }
}

/// Stores an optional GitHub token in the Keychain to raise the request limit.
struct GitHubTokenSheet: View {
    @Environment(\.dismiss) private var dismiss
    let store: UpdatesStore
    @State private var token = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("GitHub Token").atlasHeading().accessibilityAddTraits(.isHeader)
                Text("Optional. Raises GitHub’s limit from 60 to 5,000 requests an hour.")
                    .foregroundStyle(AtlasColor.muted)
                    .help("A fine-grained token with no permissions is enough to read public repositories.")
            }
            if store.hasToken {
                Label("Your Keychain contains a GitHub token for Atlas.", systemImage: "key")
            }
            SecureField(store.hasToken ? "Replace Token" : "Token", text: $token)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
            Text("Atlas stores your token in Keychain and sends it only to api.github.com.")
                .font(AtlasFont.caption)
                .foregroundStyle(AtlasColor.muted)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if store.hasToken {
                    Button("Remove Token", role: .destructive) {
                        do {
                            try RemoteAccess.token.delete()
                            store.refreshTokenState()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .foregroundStyle(AtlasColor.ink)
        .padding(AtlasSpace.sheet)
        .frame(width: 460)
        .background(AtlasColor.canvas)
        .onAppear { store.refreshTokenState() }
    }

    private func save() {
        do {
            try RemoteAccess.token.save(token)
            token = ""
            store.refreshTokenState()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
