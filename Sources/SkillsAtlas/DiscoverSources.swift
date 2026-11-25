import AppKit
import AtlasCore
import SwiftUI
import UniformTypeIdentifiers

/// Lists skills in a GitHub repository, git URL, ZIP archive or folder. Kept across visits to
/// Discover. Nothing is fetched until the person lists a source, and a skill is downloaded only
/// when they review it.
@MainActor
@Observable
final class SourceBrowser {
    static let shared = SourceBrowser()

    var address = ""
    /// Bumped by Install Skill → From a Link, so the Discover field takes focus.
    var focusRequests = 0
    private(set) var source: (any SkillSource)?
    private(set) var listing: RemoteListing?
    private(set) var listingName = ""
    private(set) var listingWorking = false
    private(set) var staging: String?
    private(set) var error: String?
    private(set) var rateLimited = false
    /// The pasted Skills CLI command the current listing came from, if any.
    private(set) var command: SkillsCLICommand?
    /// Shows every skill in the source even though the command named only some.
    var showAllSkills = false
    private var generation = 0

    var canSubmit: Bool { !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !listingWorking && staging == nil }

    func listAddress() async {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if SkillsCLICommand.looksLikeCommand(text) {
            let parsed: SkillsCLICommand
            do { parsed = try SkillsCLICommand(text) } catch {
                clear()
                fail(error.localizedDescription)
                return
            }
            switch parsed.source {
            case .github(let reference):
                await list(GitHubSource(reference: reference, client: RemoteAccess.client), command: parsed)
            case .git(let url):
                await listGit(url, command: parsed)
            }
            return
        }
        if let reference = GitHubReference(text) {
            await list(GitHubSource(reference: reference, client: RemoteAccess.client))
            return
        }
        let lower = text.lowercased()
        if lower.hasPrefix("https://github.com/") || lower.hasPrefix("github.com/") || lower.hasPrefix("https://www.github.com/") {
            fail("Paste a link to a GitHub repository, a folder in one, or a SKILL.md file.")
            return
        }
        await listGit(text, command: nil)
    }

    private func listGit(_ url: String, command: SkillsCLICommand?) async {
        let git: GitSource
        do { git = try GitSource(url: url) } catch {
            fail("Paste a GitHub link, a git URL (https://, ssh:// or git@host:path) or a Skills CLI command.")
            return
        }
        listingWorking = true
        let available = await GitSource.isGitAvailable()
        listingWorking = false
        guard available else {
            fail("Git isn’t installed. Install the Xcode Command Line Tools, or use a GitHub link or ZIP file.")
            return
        }
        await list(git, command: command)
    }

    func choose(zip: Bool) async {
        let panel = NSOpenPanel()
        panel.title = zip ? "Choose a ZIP File" : "Choose a Folder"
        panel.prompt = "List Skills"
        panel.message = zip ? "Choose a ZIP archive with one or more skills." : "Choose a skill folder or a folder of skills."
        panel.canChooseFiles = zip
        panel.canChooseDirectories = !zip
        panel.allowsMultipleSelection = false
        if zip { panel.allowedContentTypes = [.zip] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        address = ""
        await list(zip ? ZipSource(file: url) : LocalFolderSource(folder: url), command: nil)
    }

    func list(_ next: any SkillSource, command: SkillsCLICommand? = nil) async {
        generation += 1
        let current = generation
        self.command = command
        showAllSkills = false
        source = next
        listing = nil
        listingName = next.displayName
        error = nil
        rateLimited = false
        listingWorking = true
        defer { if current == generation { listingWorking = false } }
        do {
            let result = try await next.list()
            guard current == generation else { return }
            listing = result
        } catch {
            guard current == generation else { return }
            fail(error)
        }
    }

    /// Downloads one skill into a private folder for the install review.
    func stage(_ skill: RemoteSkill) async -> StagedPackage? {
        guard let source, staging == nil else { return nil }
        staging = skill.id
        error = nil
        defer { staging = nil }
        do { return try await source.stage(skill) } catch {
            fail(error)
            return nil
        }
    }

    /// The skills to show: those the pasted command named, unless the person asks for all.
    func visibleSkills(in listing: RemoteListing) -> [RemoteSkill] {
        guard let command, !command.selectsAllSkills, !showAllSkills else { return listing.skills }
        let wanted = Set(command.skills.map { $0.lowercased() })
        return listing.skills.filter { wanted.contains($0.name.lowercased()) }
    }

    /// Skill names the command asked for that this source doesn't have.
    func missingSkills(in listing: RemoteListing) -> [String] {
        guard let command, !command.selectsAllSkills else { return [] }
        let names = Set(listing.skills.map { $0.name.lowercased() })
        return command.skills.filter { !names.contains($0.lowercased()) }
    }

    /// The install review, starting from the agents and location the command asked for.
    func reviewRequest(for staged: StagedPackage) -> ImportRequest {
        var request = ImportRequest(staged: staged)
        if let command {
            request.suggestedAgents = command.agents
            request.suggestedPersonal = command.global
        }
        return request
    }

    func clear() {
        generation += 1
        command = nil
        showAllSkills = false
        source = nil
        listing = nil
        error = nil
        rateLimited = false
        listingWorking = false
    }

    private func fail(_ message: String) {
        error = message
        rateLimited = false
    }

    private func fail(_ error: any Error) {
        self.error = error.localizedDescription
        rateLimited = error is GitHubRateLimitError
    }
}

/// The Install From a Source block in Discover.
struct DiscoverSourcesSection: View {
    let model: LibraryModel
    let openLibrarySkill: (String) -> Void
    @State private var browser = SourceBrowser.shared
    @State private var review: ImportRequest?
    @State private var showingToken = false
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Install From a Source").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
                Text("Paste a GitHub or git link or a Skills CLI command (npx skills add owner/repo), or choose a ZIP file or folder. Atlas reads the command without running it, and downloads a skill only when you review it.")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            controls
            if browser.listingWorking {
                ProgressView("Listing \(browser.listingName)").controlSize(.small)
            }
            if let error = browser.error {
                HStack(spacing: 10) {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if browser.rateLimited {
                        Button("GitHub Token…") { showingToken = true }.buttonStyle(AtlasButtonStyle())
                    }
                }
            }
            if let listing = browser.listing { results(listing) }
        }
        .sheet(item: $review) { ImportSheet(request: $0, model: model) }
        .onChange(of: browser.focusRequests, initial: true) { _, requests in
            if requests > 0 { fieldFocused = true }
        }
        .sheet(isPresented: $showingToken) { GitHubTokenSheet(store: UpdatesStore.shared) }
    }

    private var controls: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "link").foregroundStyle(AtlasColor.muted).accessibilityHidden(true)
                TextField("https://github.com/owner/repo or npx skills add owner/repo", text: $browser.address)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("GitHub Link, Git URL or Skills CLI Command")
                    .focused($fieldFocused)
                    .onSubmit { Task { await browser.listAddress() } }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .background(AtlasColor.canvas, in: shape)
            .overlay(shape.strokeBorder(fieldFocused ? AtlasColor.focus : AtlasColor.border).allowsHitTesting(false))
            Button("List Skills") { Task { await browser.listAddress() } }
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .disabled(!browser.canSubmit)
                .help("Read the list of skills from this link or command. GitHub sources use one request. Atlas never runs the command.")
            Button("Choose ZIP…") { Task { await browser.choose(zip: true) } }
                .buttonStyle(AtlasButtonStyle())
                .disabled(browser.listingWorking || browser.staging != nil)
            Button("Choose Folder…") { Task { await browser.choose(zip: false) } }
                .buttonStyle(AtlasButtonStyle())
                .disabled(browser.listingWorking || browser.staging != nil)
        }
    }

    private func results(_ listing: RemoteListing) -> some View {
        AtlasCard {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(listing.skills.count == 1 ? "1 Skill in \(browser.listingName)" : "\(listing.skills.count) Skills in \(browser.listingName)")
                        .font(AtlasFont.section)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Clear") { browser.clear() }
                        .buttonStyle(AtlasButtonStyle())
                        .disabled(browser.staging != nil)
                }
                .padding(.horizontal, AtlasSpace.l)
                .padding(.vertical, AtlasSpace.s)
                .background(AtlasColor.inset)
                AtlasDivider()
                ForEach(listing.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "info.circle")
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AtlasSpace.l)
                        .padding(.top, 10)
                }
                if let command = browser.command { commandSummary(command, listing: listing) }
                if listing.skills.isEmpty {
                    Text("No SKILL.md files found here.")
                        .foregroundStyle(AtlasColor.muted)
                        .padding(AtlasSpace.l)
                }
                let visible = browser.visibleSkills(in: listing)
                ForEach(visible) { skill in
                    row(skill)
                    if skill.id != visible.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                }
            }
        }
    }

    private func row(_ skill: RemoteSkill) -> some View {
        let status = skill.installStatus(in: model.skills)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(skill.name).font(AtlasFont.rowTitle).lineLimit(1).help(skill.name)
                if let description = skill.description, !description.isEmpty {
                    Text(description)
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(1)
                        .help(description)
                }
                let details = details(skill)
                if !details.isEmpty {
                    Text(details).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            switch status {
            case .installed(let copies):
                Label("Installed", systemImage: "checkmark.circle")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize()
                if let id = libraryID(for: copies) {
                    Button("Open in Library") { openLibrarySkill(id) }
                        .buttonStyle(AtlasButtonStyle())
                        .accessibilityLabel("Open \(skill.name) in Library")
                }
            case .sameNameOnly:
                Text("Same Name Installed")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize()
                    .help("A skill with this name is installed from a different or unknown source")
                reviewButton(skill)
            case .notInstalled:
                reviewButton(skill)
            }
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    /// What the pasted command asked for, and what Atlas will do with it.
    private func commandSummary(_ command: SkillsCLICommand, listing: RemoteListing) -> some View {
        let missing = browser.missingSkills(in: listing)
        let shown = browser.visibleSkills(in: listing).count
        var parts: [String] = []
        if !command.agents.isEmpty { parts.append("For \(command.agents.map(\.name).formatted(.list(type: .and)))") }
        parts.append(command.global || model.project == nil ? "Personal folders" : "Project: \(model.project!.lastPathComponent)")
        if !command.unknownAgents.isEmpty { parts.append("Not managed by Atlas: \(command.unknownAgents.formatted(.list(type: .and)))") }
        if !missing.isEmpty { parts.append("Not in this source: \(missing.formatted(.list(type: .and)))") }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("From a Skills CLI command. Atlas didn’t run it.").font(AtlasFont.caption).foregroundStyle(AtlasColor.ink)
                    Text(parts.joined(separator: " · "))
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "terminal").foregroundStyle(AtlasColor.muted)
            }
            Spacer(minLength: 8)
            if !command.selectsAllSkills, shown < listing.skills.count || browser.showAllSkills {
                Button(browser.showAllSkills ? "Show Requested Only" : "Show All \(listing.skills.count)") {
                    browser.showAllSkills.toggle()
                }
                .buttonStyle(AtlasButtonStyle())
            }
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    private func details(_ skill: RemoteSkill) -> String {
        var parts: [String] = []
        if let author = skill.author { parts.append("by \(author)") }
        if let version = skill.version { parts.append("Version \(version)") }
        if let license = skill.license { parts.append(license) }
        if let date = skill.lastUpdated { parts.append("Updated \(date.formatted(date: .abbreviated, time: .omitted))") }
        return parts.joined(separator: " · ")
    }

    private func libraryID(for copies: [SkillLocation]) -> String? {
        let ids = Set(copies.map(\.id))
        return model.skills.first { $0.locations.contains { ids.contains($0.id) } }?.id
    }

    private func reviewButton(_ skill: RemoteSkill) -> some View {
        let isStaging = browser.staging == skill.id
        return ZStack {
            Button("Review…") {
                Task {
                    if let staged = await browser.stage(skill) { review = browser.reviewRequest(for: staged) }
                }
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(browser.staging != nil)
            .opacity(isStaging ? 0 : 1)
            .accessibilityHidden(isStaging)
            .accessibilityLabel("Review \(skill.name)")
            if isStaging {
                ProgressView().controlSize(.small).accessibilityLabel("Downloading \(skill.name)")
            }
        }
        .fixedSize()
    }
}
