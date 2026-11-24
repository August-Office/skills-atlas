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
    @State private var checking = false
    @State private var plan: UpdatePlan?
    @State private var preparing: String?
    @State private var error: String?
    @State private var showingToken = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Updates").font(AtlasFont.title).tracking(-0.7).accessibilityAddTraits(.isHeader)
                        Text("Atlas checks GitHub only when you choose Check for Updates. Local edits are never overwritten without asking.")
                            .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    }
                    Spacer()
                    Button("GitHub Token…") { showingToken = true }
                    Button { Task { await check() } } label: {
                        Label(checking ? "Checking…" : "Check for Updates", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(AtlasButtonStyle(prominent: true))
                    .disabled(checking || candidates.isEmpty)
                }
                .buttonStyle(AtlasButtonStyle())

                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                }
                if candidates.isEmpty {
                    ContentUnavailableView {
                        Label("No Skills to Check", systemImage: "arrow.down.circle")
                    } description: {
                        Text("Atlas can check skills installed from GitHub, through Discover or the Skills CLI. Other copies have no source to compare against.")
                    }
                    .frame(maxWidth: .infinity, minHeight: 260)
                } else {
                    DetailGroup(title: "\(candidates.count) Skills With a Known Source") {
                        ForEach(candidates) { candidate in row(candidate) }
                    }
                }
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity)
        }
        .background(AtlasColor.canvas)
        .foregroundStyle(AtlasColor.ink)
        .task(id: model.skills.count) {
            candidates = await model.library.updateCandidates(in: model.skills, project: model.project)
        }
        .sheet(item: Binding(get: { plan.map(PlanBox.init) }, set: { if $0 == nil { plan = nil } })) { box in
            UpdatePlanSheet(plan: box.plan, model: model)
        }
        .sheet(isPresented: $showingToken) { GitHubTokenSheet() }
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
            Text(statusText(status)).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
            if status?.state == .updateAvailable {
                Button(preparing == candidate.id ? "Preparing…" : "Review Update…") { Task { await review(status!) } }
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(preparing != nil)
            }
        }
    }

    private func statusText(_ status: UpdateStatus?) -> String {
        guard let status else { return "Not checked" }
        let local = status.localModifications == .modified ? " · edited here" : ""
        switch status.state {
        case .upToDate: return "Up to date" + local
        case .updateAvailable: return "Update available" + local
        case .notFound: return "No longer in the repository"
        case .failed(let reason): return reason
        }
    }

    private func check() async {
        checking = true
        error = nil
        defer { checking = false }
        let results = await UpdateChecker(client: RemoteAccess.client).check(candidates)
        statuses = Dictionary(uniqueKeysWithValues: results.map { ($0.id, $0) })
    }

    private func review(_ status: UpdateStatus) async {
        preparing = status.id
        defer { preparing = nil }
        do { plan = try await UpdateChecker(client: RemoteAccess.client).plan(status) }
        catch { self.error = error.localizedDescription }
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
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Update \(plan.location.manifest.name)").font(AtlasFont.heading)
            Text((plan.location.folder.path as NSString).abbreviatingWithTildeInPath).font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted)
            if plan.requiresDecision {
                Label(plan.localModifications == .modified
                      ? "This copy was edited after Atlas installed it. Choose how to handle your edits."
                      : "Atlas can’t tell whether this copy was edited. Choose how to handle it.",
                      systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView { PackageDifferenceView(difference: plan.difference).padding(.vertical, 4) }
                .frame(minHeight: 260)
            Text("Atlas backs up the current copy first, so you can restore it from the Versions tab.")
                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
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
            .disabled(working)
        }
        .font(AtlasFont.body)
        .padding(22)
        .frame(width: 720, height: 560)
        .background(AtlasColor.canvas)
    }

    private func apply(_ decision: UpdateDecision) {
        working = true
        Task {
            defer { working = false }
            do {
                _ = try await model.library.applyUpdate(plan, decision: decision)
                plan.staged.discard()
                await model.reload()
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
                                Text(hunk.header).font(AtlasFont.metadata).foregroundStyle(AtlasColor.muted).padding(.vertical, 2)
                                ForEach(Array(hunk.lines.enumerated()), id: \.offset) { _, line in
                                    Text(verbatim: prefix(line.kind) + line.text)
                                        .font(AtlasFont.metadata)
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
            Text("GitHub Token").font(AtlasFont.heading)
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
        .padding(22)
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
                    Text("Atlas didn’t install this copy, so it has no install record. Its source shows under Overview when Atlas can work it out.")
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
            Text("Add From a Source").font(AtlasFont.heading)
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
                            Text([skill.author, skill.license, skill.version].compactMap { $0 }.joined(separator: " · "))
                                .font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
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
        .padding(22)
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
