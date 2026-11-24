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

/// Update checks for skills with a known GitHub source. Nothing goes online until the person asks.
struct UpdatesView: View {
    let model: LibraryModel
    let openSkill: (String) -> Void
    @State private var candidates: [UpdateCandidate] = []
    @State private var statuses: [String: UpdateStatus] = [:]
    @State private var checkTotal: Int?
    @State private var loadingCandidates = true
    @State private var updated = Set<String>()
    @State private var plan: UpdatePlan?
    @State private var preparing: String?
    @State private var error: String?
    @State private var showingToken = false
    @State private var bulk: BulkUpdate?
    @State private var confirmingUpdateAll = false
    @State private var summary: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Updates").atlasTitle().accessibilityAddTraits(.isHeader)
                        Text("Choose Check for Updates to compare your copies with GitHub. Atlas asks before replacing local edits.")
                            .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    }
                    Spacer()
                    Button("GitHub Token…") { showingToken = true }
                        .disabled(checkTotal != nil || preparing != nil || bulk != nil)
                    Button(readyToUpdate.isEmpty ? "Update All…" : "Update All (\(readyToUpdate.count))") {
                        confirmingUpdateAll = true
                    }
                    .disabled(readyToUpdate.isEmpty || checkTotal != nil || preparing != nil || bulk != nil)
                    .help("Update every copy that has a newer version and no local edits. Copies with edits are skipped.")
                    Button { Task { await check() } } label: {
                        Label(checkTotal != nil ? "Checking…" : "Check for Updates", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(checkTotal != nil || preparing != nil || bulk != nil || loadingCandidates || candidates.isEmpty)
                }
                .buttonStyle(AtlasButtonStyle())

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                }
                if let checkTotal {
                    ProgressView(value: Double(statuses.count), total: Double(checkTotal)) {
                        Text("Checking for updates…")
                    } currentValueLabel: {
                        Text("\(statuses.count) of \(checkTotal) checked")
                    }
                    .progressViewStyle(.linear)
                }
                if let bulk {
                    ProgressView(value: Double(bulk.done), total: Double(bulk.total)) {
                        Text(bulk.name.isEmpty ? "Updating skills…" : "Updating \(bulk.name)…")
                    } currentValueLabel: {
                        Text("\(bulk.done) of \(bulk.total)")
                    }
                    .progressViewStyle(.linear)
                }
                if let summary {
                    Text(summary).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
                if (loadingCandidates || model.loading) && candidates.isEmpty {
                    ProgressView("Finding installed skills…")
                } else if candidates.isEmpty {
                    ContentUnavailableView {
                        Label("No Skills to Check", systemImage: "arrow.down.circle")
                    } description: {
                        Text("To check for updates, Atlas needs a GitHub source for the installed copy.")
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    DetailGroup(title: "\(candidates.count) Skills With a Known Source" + (statuses.isEmpty && checkTotal == nil ? " · Not Checked Yet" : "")) {
                        ForEach(candidates) { candidate in row(candidate) }
                    }
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        .task(id: model.loading) {
            if !model.loading { await loadCandidates() }
        }
        .sheet(item: Binding(get: { plan.map(PlanBox.init) }, set: { if $0 == nil { plan = nil } })) { box in
            UpdatePlanSheet(plan: box.plan, model: model) {
                statuses.removeValue(forKey: box.id)
                updated.insert(box.id)
                syncOutdatedSkills()
            }
        }
        .sheet(isPresented: $showingToken) { GitHubTokenSheet() }
        .confirmationDialog(updateAllTitle, isPresented: $confirmingUpdateAll, titleVisibility: .visible) {
            Button(updateAllButton) { Task { await updateAll() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(updateAllMessage)
        }
    }

    private func row(_ candidate: UpdateCandidate) -> some View {
        let status = statuses[candidate.id]
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Button(candidate.location.manifest.name) {
                    if let skill = model.skills.first(where: { $0.locations.contains { $0.id == candidate.id } }) { openSkill(skill.id) }
                }
                .buttonStyle(.link)
                .font(AtlasFont.rowTitle)
                Text("\(candidate.reference.owner)/\(candidate.reference.repo) · \((candidate.location.folder.path as NSString).abbreviatingWithTildeInPath)")
                    .font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if preparing == candidate.id {
                ProgressView("Downloading and comparing files…").controlSize(.small)
            } else {
                let text = updated.contains(candidate.id) ? "Updated" : statusText(status)
                if !text.isEmpty {
                    Text(text).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                }
            }
            if let status, status.state == .updateAvailable, preparing != candidate.id {
                Button("Review Update…") { Task { await review(status) } }
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(checkTotal != nil || preparing != nil || bulk != nil)
            }
        }
    }

    /// Copies with a newer version and no local edits. Safe to update without a per-copy review.
    private var readyToUpdate: [UpdateStatus] {
        availableUpdates.filter { $0.localModifications == .unmodified }
    }

    /// Copies with a newer version that have local edits, or whose edits Atlas can't tell about.
    private var needsReview: [UpdateStatus] {
        availableUpdates.filter { $0.localModifications != .unmodified }
    }

    private var availableUpdates: [UpdateStatus] {
        statuses.values
            .filter { $0.state == .updateAvailable }
            .sorted { $0.candidate.location.manifest.name.localizedCaseInsensitiveCompare($1.candidate.location.manifest.name) == .orderedAscending }
    }

    private var updateAllTitle: String {
        readyToUpdate.count == 1 ? "Update 1 skill?" : "Update \(readyToUpdate.count) skills?"
    }

    private var updateAllButton: String {
        readyToUpdate.count == 1 ? "Update 1 Skill" : "Update \(readyToUpdate.count) Skills"
    }

    private var updateAllMessage: String {
        var text = "Atlas backs up each copy before replacing it, so you can restore it from the Versions tab."
        if !needsReview.isEmpty {
            text += " \(needsReview.count) with local edits will be skipped. Review those one at a time."
        }
        return text
    }

    /// Applies every copy that's ready, one after another. A copy that turns out to have local edits
    /// after download is skipped, and a failure only stops that copy.
    private func updateAll() async {
        let targets = readyToUpdate
        guard !targets.isEmpty, checkTotal == nil, preparing == nil, bulk == nil else { return }
        error = nil
        summary = nil
        bulk = BulkUpdate(done: 0, total: targets.count, name: "")
        var applied = 0
        var skipped = 0
        var failures: [String] = []
        for status in targets {
            let name = status.candidate.location.manifest.name
            bulk?.name = name
            do {
                let plan = try await UpdateChecker(client: RemoteAccess.client).plan(status)
                defer { plan.staged.discard() }
                if plan.requiresDecision {
                    skipped += 1
                } else {
                    _ = try await model.library.applyUpdate(plan, decision: .update)
                    statuses.removeValue(forKey: status.id)
                    updated.insert(status.id)
                    applied += 1
                }
            } catch {
                failures.append("\(name): \(error.localizedDescription)")
            }
            bulk?.done += 1
        }
        bulk?.name = "refreshing your library"
        await model.reload()
        syncOutdatedSkills()
        bulk = nil

        var parts = ["Updated \(applied) \(applied == 1 ? "skill" : "skills")."]
        if skipped > 0 { parts.append("Skipped \(skipped) with local edits.") }
        summary = parts.joined(separator: " ")
        if !failures.isEmpty { error = "Couldn’t update: " + failures.joined(separator: "; ") }
    }

    private func statusText(_ status: UpdateStatus?) -> String {
        // Before the first check the group header says "Not checked yet" once, not on every row.
        guard let status else { return checkTotal == nil ? "" : "Waiting…" }
        let local = status.localModifications == .modified ? " · edited here" : ""
        switch status.state {
        case .upToDate: return "Up to date" + local
        case .updateAvailable: return "Update available" + local
        case .notFound: return "No longer in the repository"
        case .failed(let reason): return reason
        }
    }

    private func loadCandidates() async {
        loadingCandidates = true
        let found = await model.library.updateCandidates(in: model.skills, project: model.project)
        guard !Task.isCancelled else { return }
        candidates = found
        loadingCandidates = false
    }

    private func check() async {
        guard checkTotal == nil, preparing == nil, bulk == nil, !candidates.isEmpty else { return }
        let copies = candidates
        checkTotal = copies.count
        error = nil
        summary = nil
        updated.removeAll()
        statuses.removeAll()
        defer { checkTotal = nil }
        _ = await UpdateChecker(client: RemoteAccess.client).check(copies) { batch in
            await MainActor.run {
                for result in batch { statuses[result.id] = result }
            }
        }
        syncOutdatedSkills()
    }

    /// Health reads this set. A skill is outdated while any of its copies has an update available.
    private func syncOutdatedSkills() {
        let copies = Set(availableUpdates.map { $0.candidate.location.id })
        model.outdatedSkillIDs = Set(model.skills.filter { skill in
            skill.locations.contains { copies.contains($0.id) }
        }.map(\.id))
    }

    private func review(_ status: UpdateStatus) async {
        guard checkTotal == nil, preparing == nil, bulk == nil else { return }
        error = nil
        preparing = status.id
        defer { preparing = nil }
        do { plan = try await UpdateChecker(client: RemoteAccess.client).plan(status) }
        catch { self.error = error.localizedDescription }
    }

    private struct BulkUpdate {
        var done: Int
        let total: Int
        var name: String
    }

    private struct PlanBox: Identifiable {
        let plan: UpdatePlan
        var id: String { plan.status.id }
    }
}

/// Shows exactly what an update changes, then applies the person's decision.
private struct UpdatePlanSheet: View {
    @Environment(\.dismiss) private var dismiss
    let plan: UpdatePlan
    let model: LibraryModel
    let didUpdate: () -> Void
    @State private var progress: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Update \(plan.location.manifest.name)").atlasHeading()
            Text((plan.location.folder.path as NSString).abbreviatingWithTildeInPath).font(AtlasFont.mono).foregroundStyle(AtlasColor.muted)
            if plan.requiresDecision {
                Label(plan.localModifications == .modified
                      ? "This copy has local edits. Choose what to do with them."
                      : "Atlas can’t tell whether this copy was edited. Choose how to handle it.",
                      systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView { PackageDifferenceView(difference: plan.difference).padding(.vertical, 4) }
                .frame(minHeight: 260)
            Text("Atlas backs up the current copy first, so you can restore it from the Versions tab.")
                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            if let progress {
                ProgressView(progress).controlSize(.small)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle") }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { plan.staged.discard(); dismiss() }.keyboardShortcut(.cancelAction)
                if plan.requiresDecision {
                    Button("Keep My Edits as a Backup") { apply(.keepBoth) }
                    Button("Replace My Edits", role: .destructive) { apply(.overwriteLocalChanges) }
                } else {
                    Button("Update") { apply(.update) }
                        .buttonStyle(AtlasButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(progress != nil)
        }
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(width: 720, height: 560)
        .background(AtlasColor.canvas)
        .interactiveDismissDisabled(progress != nil)
    }

    private func apply(_ decision: UpdateDecision) {
        guard progress == nil else { return }
        error = nil
        progress = "Backing up your copy and installing the update…"
        Task {
            defer { progress = nil }
            do {
                _ = try await model.library.applyUpdate(plan, decision: decision)
                plan.staged.discard()
                progress = "Refreshing your library…"
                await model.reload()
                didUpdate()
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

/// Added, removed and changed files, with line diffs for text.
struct PackageDifferenceView: View {
    let difference: PackageDifference

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if difference.isIdentical {
                Label("The packages are identical.", systemImage: "checkmark.circle")
            } else {
                Text("\(difference.added.count) added · \(difference.removed.count) removed · \(difference.modified.count) changed · \(difference.unchangedCount) unchanged")
                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            }
            ForEach(difference.files) { file in
                DisclosureGroup {
                    if file.isBinary {
                        Text("Binary file: \(file.oldSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "none") → \(file.newSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "none")")
                            .font(AtlasFont.caption)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(file.hunks.enumerated()), id: \.offset) { _, hunk in
                                Text(hunk.header).font(AtlasFont.mono).foregroundStyle(AtlasColor.muted).padding(.vertical, 2)
                                ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                                    Text(verbatim: prefix(line.kind) + line.text)
                                        .font(AtlasFont.mono)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(background(line.kind))
                                }
                            }
                        }
                        .textSelection(.enabled)
                    }
                } label: {
                    HStack {
                        Text(file.status.rawValue.capitalized).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).frame(width: 64, alignment: .leading)
                        Text(file.path).font(AtlasFont.metadata)
                        if file.executableChanged { Text("Executable changed").font(AtlasFont.caption) }
                    }
                }
            }
        }
    }

    private func prefix(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: "+ "
        case .removed: "− "
        case .context: "  "
        }
    }

    private func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: Color.green.opacity(0.12)
        case .removed: Color.red.opacity(0.12)
        case .context: .clear
        }
    }
}

/// Stores an optional GitHub token in the Keychain to raise the request limit from 60 an hour.
private struct GitHubTokenSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var hasToken = RemoteAccess.token.token() != nil
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("GitHub Token").atlasHeading()
            Text("Optional. Without a token GitHub allows 60 requests an hour. A token with no scopes (read-only public access) raises that to 5,000. Atlas keeps it in your Keychain and sends it only to api.github.com.")
                .foregroundStyle(AtlasColor.muted).fixedSize(horizontal: false, vertical: true)
            SecureField(hasToken ? "A token is saved" : "Token", text: $token)
            if let error { Label(error, systemImage: "exclamationmark.triangle") }
            HStack {
                if hasToken {
                    Button("Remove Token", role: .destructive) {
                        do { try RemoteAccess.token.delete(); hasToken = false } catch { self.error = error.localizedDescription }
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do { try RemoteAccess.token.save(token.trimmingCharacters(in: .whitespacesAndNewlines)); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .disabled(token.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .buttonStyle(AtlasButtonStyle())
        }
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(width: 460)
        .background(AtlasColor.canvas)
    }
}

/// Source, version history, comparisons and rollback for one copy, shown in the inspector.
struct SkillVersionsView: View {
    let model: LibraryModel
    let skill: Skill
    let location: SkillLocation
    @State private var receipt: InstallReceipt?
    @State private var history: [BackupVersion] = []
    @State private var comparison: (title: String, difference: PackageDifference)?
    @State private var restoring: BackupVersion?
    @State private var error: String?

    var body: some View {
        Group {
            DetailGroup(title: "Source") {
                if let receipt {
                    labeled("Installed", receipt.installedAt.formatted(date: .abbreviated, time: .shortened))
                    if let updated = receipt.updatedAt { labeled("Updated", updated.formatted(date: .abbreviated, time: .shortened)) }
                    if let provenance = receipt.provenance {
                        if let repository = provenance.repository { labeled("Repository", repository) }
                        if let path = provenance.path { labeled("Path", path) }
                        if let commit = provenance.commit { labeled("Commit", String(commit.prefix(12))) }
                        if let version = provenance.version { labeled("Version", version) }
                    } else {
                        labeled("From", receipt.source)
                    }
                    if let restored = receipt.restoredFrom { labeled("Restored From", restored) }
                } else {
                    Text("Atlas has no install record for this copy. Check Overview for its source, if known.")
                        .foregroundStyle(AtlasColor.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let fingerprint = location.fingerprint {
                    labeled("Fingerprint", String(fingerprint.dropFirst("sha256:".count).prefix(12)))
                }
                if location.hasLocalModifications {
                    Label("Edited since Atlas installed it.", systemImage: "pencil").font(AtlasFont.caption)
                }
            }

            DetailGroup(title: "Earlier Versions") {
                if history.isEmpty {
                    Text("No backups yet. Atlas backs up a copy before every update, restore or replacement.")
                        .foregroundStyle(AtlasColor.muted).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(history) { version in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(version.createdAt.formatted(date: .abbreviated, time: .shortened)).font(AtlasFont.rowTitle)
                            Text("\(version.reason.rawValue.capitalized)\(version.pinned ? " · kept" : "") · \(ByteCountFormatter.string(fromByteCount: version.totalBytes, countStyle: .file))")
                                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                        }
                        Spacer()
                        Button("Compare") { compare(with: version) }
                        Button("Restore…") { restoring = version }.disabled(!location.canRemove)
                    }
                    .buttonStyle(AtlasButtonStyle())
                }
                Button("Back Up Now") {
                    Task {
                        do { _ = try await model.library.backUp(location); await load() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                .buttonStyle(AtlasButtonStyle())
            }

            let others = skill.otherPackages(than: location)
            if !others.isEmpty {
                DetailGroup(title: "Other Copies") {
                    ForEach(others) { other in
                        HStack {
                            Text(InstructionView.shortPath(other)).font(AtlasFont.metadata).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Compare") { compare(with: other) }.buttonStyle(AtlasButtonStyle())
                        }
                    }
                }
            }

            if let comparison {
                DetailGroup(title: comparison.title) { PackageDifferenceView(difference: comparison.difference) }
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle") }
        }
        .task(id: location.id + (location.fingerprint ?? "")) { await load() }
        .alert("Restore This Version?", isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Restore") {
                guard let version = restoring else { return }
                Task {
                    do { _ = try await model.library.rollback(location: location, to: version); await model.reload() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: {
            Text("Atlas backs up the current copy first, so you can undo this.")
        }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        LabeledContent(title) { Text(value).textSelection(.enabled).multilineTextAlignment(.trailing) }
    }

    private func load() async {
        receipt = await model.library.receipt(for: location)
        history = await model.library.versionHistory(for: location)
    }

    private func compare(with version: BackupVersion) {
        Task {
            do { comparison = ("Changes Since \(version.createdAt.formatted(date: .abbreviated, time: .shortened))", try await model.library.compare(location, with: version)) }
            catch { self.error = error.localizedDescription }
        }
    }

    private func compare(with other: SkillLocation) {
        Task {
            do { comparison = ("Compared With \(InstructionView.shortPath(other))", try await model.library.compare(other.folder, location.folder)) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// Lists skills from a GitHub repository, git URL, ZIP archive or folder, then hands one to the review sheet.
struct DiscoverSourcesSheet: View {
    @Environment(\.dismiss) private var dismiss
    let model: LibraryModel
    @State private var address = ""
    @State private var listing: RemoteListing?
    @State private var source: (any SkillSource)?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add From a Source").atlasHeading()
            Text("Paste a GitHub repository, folder or SKILL.md link, or a git URL. Atlas lists the skills it finds and downloads one only when you review it.")
                .foregroundStyle(AtlasColor.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                TextField("https://github.com/owner/repo", text: $address).onSubmit { list() }
                Button("List Skills") { list() }.disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
            HStack {
                Button("Choose ZIP File…") { choose(zip: true) }
                Button("Choose Folder…") { choose(zip: false) }
            }
            if working { ProgressView().controlSize(.small) }
            if let error { Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true) }
            if let listing {
                ForEach(listing.warnings, id: \.self) { Label($0, systemImage: "info.circle").font(AtlasFont.caption) }
                List(listing.skills, id: \.id) { skill in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(skill.name).font(AtlasFont.rowTitle)
                            if let description = skill.description { Text(description).font(AtlasFont.caption).lineLimit(2) }
                            let details = [skill.author.map { "By " + $0 }, skill.license, skill.version].compactMap { $0 }
                            if !details.isEmpty {
                                Text(details.joined(separator: " · "))
                                    .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                            }
                        }
                        Spacer()
                        Button("Review…") { review(skill) }.disabled(working)
                    }
                }
                .frame(minHeight: 240)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .buttonStyle(AtlasButtonStyle())
        .font(AtlasFont.body)
        .padding(AtlasSpace.sheet)
        .frame(width: 620)
        .background(AtlasColor.canvas)
    }

    private func list() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let reference = GitHubReference(text) {
                start(GitHubSource(reference: reference, client: RemoteAccess.client))
            } else {
                start(try GitSource(url: text))
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func choose(zip: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = zip
        panel.canChooseDirectories = !zip
        if zip { panel.allowedContentTypes = [.zip] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        start(zip ? ZipSource(file: url) : LocalFolderSource(folder: url))
    }

    private func start(_ next: any SkillSource) {
        source = next
        working = true
        error = nil
        listing = nil
        Task {
            defer { working = false }
            do { listing = try await next.list() } catch { self.error = error.localizedDescription }
        }
    }

    private func review(_ skill: RemoteSkill) {
        guard let source else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let staged = try await source.stage(skill)
                dismiss()
                model.importing = ImportRequest(staged: staged)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
