import AtlasCore
import SwiftUI

/// Source, version history and comparisons for one copy, shown in the inspector's Versions tab.
struct SkillVersionsView: View {
    let model: LibraryModel
    let skill: Skill
    let location: SkillLocation
    var showsHistory = true
    @State private var receipt: InstallReceipt?
    @State private var lock: SkillsCLILockEntry?
    @State private var lockModified: Bool?
    @State private var history: [BackupVersion] = []
    @State private var loaded = false
    @State private var comparison: Comparison?
    @State private var restoring: BackupVersion?
    @State private var working = false
    @State private var message: String?
    @State private var error: String?

    private struct Comparison: Identifiable {
        let id = UUID()
        let title: String
        let subtitle: String
        let newLabel: String
        let difference: PackageDifference
        let restore: BackupVersion?
    }

    /// Atlas replaces real folders only; links and caches are restored at their original.
    private var canReplace: Bool { !location.linked && [.personal, .project].contains(location.scope) }

    var body: some View {
        Group {
            if showsHistory {
                source
                versions
            }
            otherCopies
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: location.id + (location.fingerprint ?? "")) { if showsHistory { await load() } }
        .sheet(item: $comparison) { item in
            DiffSheet(title: item.title, subtitle: item.subtitle, difference: item.difference,
                      oldLabel: "This Copy", newLabel: item.newLabel,
                      actionTitle: item.restore != nil && canReplace ? "Restore…" : nil,
                      action: item.restore.map { version in { restoring = version } })
        }
        .alert(restoring.map { "Restore the Version From \(Self.date($0.createdAt))?" } ?? "",
               isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
            Button("Cancel", role: .cancel) {}
            Button("Restore") { if let version = restoring { restore(version) } }
        } message: {
            Text("Atlas backs up this copy first, then replaces it with the saved version. You can restore the backup later from Earlier Versions.")
        }
    }

    // MARK: - Source

    private var source: some View {
        DetailGroup(title: "Source", icon: "shippingbox") {
            if let provenance = receipt?.provenance ?? lock?.provenance {
                fact("From", Self.name(of: provenance.kind) + (receipt == nil && lock != nil && provenance.kind != .skillsCLI ? " · Skills CLI" : ""))
                if let github = provenance.github {
                    LabeledContent("Repository") {
                        Link("\(github.owner)/\(github.repo)", destination: github.webURL(path: provenance.path ?? "", ref: provenance.commit ?? provenance.ref))
                            .help("Open on GitHub at the installed commit")
                    }
                } else if let repository = provenance.repository {
                    fact("Repository", repository)
                }
                if let path = provenance.path, !path.isEmpty { fact("Path", path) }
                if let ref = provenance.ref { fact("Branch or Tag", ref) }
                if let commit = provenance.commit { fact("Commit", String(commit.prefix(12)), help: commit) }
                if let version = provenance.version ?? lock?.version { fact("Version", version) }
            } else if let receipt {
                fact("From", receipt.source)
            }
            if let receipt {
                fact("Installed", Self.date(receipt.installedAt))
                if let updated = receipt.updatedAt { fact("Updated", Self.date(updated)) }
                if let restored = receipt.restoredFrom { fact("Restored From", restored) }
            } else if let lock {
                if let installed = lock.installedAt { fact("Installed", Self.date(installed)) }
                if let updated = lock.updatedAt { fact("Updated", Self.date(updated)) }
            }
            if let fingerprint = location.fingerprint {
                fact("Fingerprint", String(fingerprint.dropFirst("sha256:".count).prefix(12)), help: fingerprint)
            }
            if receipt != nil || lock != nil {
                fact("Local Changes", localChanges)
            } else if loaded {
                Text("Nothing records where this copy came from.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var localChanges: String {
        if let installed = receipt?.fingerprint, let current = location.fingerprint {
            return installed == current ? "None" : "Edited Since Install"
        }
        switch lockModified {
        case true?: return "Edited Since Install"
        case false?: return "None"
        case nil: return "Unknown"
        }
    }

    // MARK: - History

    private var versions: some View {
        DetailGroup(title: "Earlier Versions", icon: "clock.arrow.circlepath") {
            if history.isEmpty && loaded {
                Text("No earlier versions yet. Atlas saves one before every update.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(history) { version in
                versionRow(version)
                if version.id != history.last?.id { AtlasDivider() }
            }
            if let message {
                Label(message, systemImage: "checkmark.circle")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
            HStack {
                Button("Back Up Now") { backUp() }
                    .buttonStyle(AtlasButtonStyle())
                    .disabled(working || !canReplace)
                    .help(canReplace ? "Save a copy of this skill now" : "Back up the original folder this copy links to")
                if working { AtlasProgress("Backing up") }
            }
        }
    }

    private func versionRow(_ version: BackupVersion) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                versionLabel(version)
                Spacer(minLength: 4)
                versionButtons(version)
            }
            VStack(alignment: .leading, spacing: 8) {
                versionLabel(version)
                HStack(spacing: 8) { versionButtons(version) }
            }
        }
        .buttonStyle(AtlasButtonStyle())
    }

    private func versionLabel(_ version: BackupVersion) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Self.date(version.createdAt)).font(AtlasFont.rowTitle)
                    if version.pinned {
                        Text("Kept")
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .padding(.horizontal, AtlasSpace.xs)
                            .background(AtlasColor.fill, in: RoundedRectangle(cornerRadius: AtlasRadius.badge, style: .continuous))
                            .help("Atlas never removes this backup automatically")
                    }
                }
                Text(detail(version))
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .help(version.originalPath == location.folder.path ? "" : "Saved from \(version.originalPath)")
            }
            .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func versionButtons(_ version: BackupVersion) -> some View {
        Button("Compare…") { compare(with: version) }
            .help("See what restoring this version would change")
        Button("Restore…") { restoring = version }
            .disabled(working || !canReplace || version.fingerprint == location.fingerprint)
            .help(version.fingerprint == location.fingerprint ? "This copy already matches this version" : "Replace this copy with this version")
    }

    private func detail(_ version: BackupVersion) -> String {
        var parts = [Self.reason(version.reason)]
        if let number = version.version { parts.append("Version \(number)") }
        parts.append(ByteCountFormatter.string(fromByteCount: version.totalBytes, countStyle: .file))
        if version.originalPath != location.folder.path { parts.append("Other Copy") }
        return parts.joined(separator: " · ")
    }

    // MARK: - Other copies

    @ViewBuilder
    private var otherCopies: some View {
        let others = skill.locations.filter { $0.id != location.id }
        if !others.isEmpty {
            DetailGroup(title: "Other Copies", icon: "square.on.square") {
                ForEach(others) { other in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(InstructionView.shortPath(other))
                                .font(AtlasFont.mono)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(other.folder.path)
                            let comparison = PackageComparisonSummary([location.fingerprint, other.fingerprint])
                            Text(comparison.isIncomplete ? "Comparison incomplete" : comparison.differs ? "Different files" : "Same files")
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                        }
                        Spacer(minLength: 4)
                        Button("Compare…") { compare(with: other) }
                            .buttonStyle(AtlasButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func fact(_ title: String, _ value: String, help: String? = nil) -> some View {
        LabeledContent(title) {
            Text(value)
                .multilineTextAlignment(.trailing)
                .copyable(value)
                .help(help ?? value)
        }
    }

    private func load() async {
        let library = model.library
        receipt = await library.receipt(for: location)
        history = await library.versionHistory(for: location)
        let folder = location.resolvedFolder.standardizedFileURL.path
        let entry = await library.skillsCLIEntries(project: model.project)
            .first { $0.folder.resolvingSymlinksInPath().standardizedFileURL.path == folder }
        lock = entry
        lockModified = if let entry { await library.skillsCLIHasLocalModifications(entry) } else { nil }
        loaded = true
    }

    private func compare(with version: BackupVersion) {
        Task {
            do {
                let difference = try await model.library.compare(location, with: version)
                comparison = Comparison(
                    title: "Compare With Earlier Version",
                    subtitle: "What changes if you restore the version from \(Self.date(version.createdAt)).",
                    newLabel: "Saved Version", difference: difference, restore: version
                )
            } catch { self.error = error.localizedDescription }
        }
    }

    private func compare(with other: SkillLocation) {
        Task {
            do {
                let difference = try await model.library.compare(location.folder, other.folder)
                comparison = Comparison(
                    title: "Compare Copies",
                    subtitle: "\(InstructionView.shortPath(location)) compared with \(InstructionView.shortPath(other)).",
                    newLabel: "Other Copy", difference: difference, restore: nil
                )
            } catch { self.error = error.localizedDescription }
        }
    }

    private func backUp() {
        working = true
        error = nil
        message = nil
        Task {
            defer { working = false }
            do {
                _ = try await model.library.backUp(location)
                history = await model.library.versionHistory(for: location)
                message = "Backed up."
            } catch { self.error = error.localizedDescription }
        }
    }

    private func restore(_ version: BackupVersion) {
        working = true
        error = nil
        message = nil
        Task {
            defer { working = false }
            do {
                let outcome = try await model.library.rollbackReportingLock(location: location, to: version)
                var text = outcome.backup == nil ? "This copy already matched that version." : "Version restored. You can find the previous copy in Earlier Versions."
                if case .skipped = outcome.lock, let note = outcome.lock.note { text += " " + note }
                message = text
                history = await model.library.versionHistory(for: location)
                await model.reload()
            } catch { self.error = error.localizedDescription }
        }
    }

    // MARK: - Labels

    static func date(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    static func name(of kind: SourceKind) -> String {
        switch kind {
        case .skillsSh: "Skills.sh"
        case .github: "GitHub"
        case .git: "Git"
        case .zip: "ZIP Archive"
        case .local: "Folder"
        case .wellKnown: "Website"
        case .iCloud: "iCloud Drive"
        case .skillsCLI: "Skills CLI"
        }
    }

    static func reason(_ reason: BackupVersion.Reason) -> String {
        switch reason {
        case .update: "Before Update"
        case .overwrite: "Before Overwrite"
        case .keepBoth: "Kept Local Changes"
        case .rollback: "Before Restore"
        case .manual: "Manual Backup"
        case .iCloud: "Before iCloud Change"
        }
    }
}
