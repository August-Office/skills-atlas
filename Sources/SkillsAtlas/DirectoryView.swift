import AtlasCore
import SwiftUI

@MainActor
@Observable
final class DirectorySearch {
    struct Request: Identifiable {
        let id = UUID()
        let query: String
    }

    enum Status {
        case idle, loading, results([DirectorySkill]), failed(String)
    }

    enum PopularStatus {
        case idle, loading, loaded([DirectorySkill]), failed
    }

    var query = ""
    private(set) var request: Request?
    private(set) var status: Status = .idle
    /// Most-installed skills across the topic shortcuts, shown before the person searches.
    private(set) var popular: PopularStatus = .idle

    static let topics = ["Design", "Frontend", "Testing", "Documentation", "Mobile", "Databases"]

    /// Skills.sh has no popularity listing, so Atlas searches each topic and ranks the union by installs.
    /// Loaded once per launch.
    func loadPopular() async {
        switch popular {
        case .loading, .loaded: return
        case .idle, .failed: break
        }
        popular = .loading
        let found = await withTaskGroup(of: [DirectorySkill].self) { group in
            for topic in Self.topics {
                group.addTask { (try? await SkillsDirectory.search(topic)) ?? [] }
            }
            var all: [DirectorySkill] = []
            for await skills in group { all += skills }
            return all
        }
        var seen = Set<String>()
        let ranked = found
            .filter { $0.canDownload && seen.insert($0.id.lowercased()).inserted }
            .sorted { ($0.installs ?? 0) > ($1.installs ?? 0) }
        popular = ranked.isEmpty ? .failed : .loaded(Array(ranked.prefix(12)))
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSubmit: Bool { (2...2048).contains(trimmedQuery.count) }

    func submit() {
        let input = trimmedQuery
        guard canSubmit else { return }
        if input.contains("://") {
            guard let url = URL(string: input), let skill = DirectorySkill(page: url) else {
                request = nil
                status = .failed("Enter a search term or paste a direct link to a skill on Skills.sh.")
                return
            }
            show(skill)
        } else if input.count <= 160 {
            status = .loading
            request = Request(query: input)
        } else {
            request = nil
            status = .failed("Use up to 160 characters when searching by topic or name.")
        }
    }

    /// What Home's search does on Skills.sh: a pasted `npx skills add …` goes to Install From a Source,
    /// which reads it without running it; anything else searches. Returns true when it went to sources.
    func submitFromField() -> Bool {
        if SkillsCLICommand.looksLikeCommand(query) {
            let sources = SourceBrowser.shared
            sources.address = query.trimmingCharacters(in: .whitespacesAndNewlines)
            query = ""
            reset()
            Task { await sources.listAddress() }
            return true
        }
        submit()
        return false
    }

    func show(_ skill: DirectorySkill) {
        query = skill.page?.absoluteString ?? skill.id
        request = Request(query: query)
        status = .results([skill])
    }

    func reset() {
        request = nil
        status = .idle
    }

    func fetch(_ request: Request) async {
        do {
            let skills = try await SkillsDirectory.search(request.query)
            guard !Task.isCancelled, self.request?.id == request.id else { return }
            status = .results(skills)
        } catch {
            guard !Task.isCancelled, self.request?.id == request.id else { return }
            status = .failed(error.localizedDescription)
        }
    }
}

struct DirectoryView: View {
    @Bindable var search: DirectorySearch
    let model: LibraryModel
    let openLibrarySkill: (String) -> Void
    @State private var downloading: DirectorySkill?
    @State private var downloadFailure: DownloadFailure?
    @State private var review: ImportRequest?

    private struct DownloadFailure {
        let skill: DirectorySkill
        let message: String
    }

    private var installed: [String: Skill] {
        var matches: [String: Skill] = [:]
        for skill in model.skills {
            for location in skill.locations where location.scope != .cache {
                guard let id = location.directorySkill?.id.lowercased(), matches[id] == nil else { continue }
                matches[id] = skill
            }
        }
        return matches
    }

    var body: some View {
        // Search and topics live in Home's search field; this is the results and popular list under it.
        VStack(alignment: .leading, spacing: AtlasSpace.l) {
            if let failure = downloadFailure {
                downloadError(failure)
            }
            results
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: search.request?.id) {
            downloadFailure = nil
            downloading = nil
        }
        .onChange(of: search.query) { _, query in
            if query.isEmpty {
                search.reset()
                downloadFailure = nil
                downloading = nil
            }
        }
        .task(id: search.request?.id) {
            if let request = search.request, case .loading = search.status { await search.fetch(request) }
        }
        .task(id: downloading?.id) {
            if let downloading { await download(downloading) }
        }
        .sheet(item: $review) { request in
            ImportSheet(request: request, model: model)
        }
    }

    @ViewBuilder
    private var results: some View {
        switch search.status {
        case .idle:
            switch search.popular {
            case .loaded(let skills):
                skillList(skills, title: "Popular on Skills.sh",
                          subtitle: "Choose Review to download a skill and inspect its files before installing it.")
            case .idle:
                // Home is the start page, so the popular list waits to be asked for: opening Atlas
                // shouldn't contact Skills.sh. Once loaded it stays for the rest of the launch.
                AtlasCard(fill: AtlasColor.inset) {
                    HStack(spacing: AtlasSpace.m) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Popular on Skills.sh").font(AtlasFont.section).accessibilityAddTraits(.isHeader)
                            Text("Load the most-installed skills by topic from Skills.sh.")
                                .font(AtlasFont.caption)
                                .foregroundStyle(AtlasColor.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: AtlasSpace.s)
                        Button("Show Popular Skills") { Task { await search.loadPopular() } }
                            .buttonStyle(AtlasButtonStyle())
                    }
                    .padding(AtlasSpace.l)
                }
            case .loading:
                AtlasProgress("Loading popular skills…")
            case .failed:
                retryNotice("Couldn’t load popular skills", detail: "Check your connection and try again.") {
                    Task { await search.loadPopular() }
                }
            }
        case .loading:
            AtlasProgress("Searching Skills.sh…")
        case .failed(let message):
            if let request = search.request, request.query == search.query.trimmingCharacters(in: .whitespacesAndNewlines) {
                retryNotice("Couldn’t search Skills.sh", detail: message) { search.submit() }
            } else {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(AtlasFont.body)
                    .foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .results(let skills) where skills.isEmpty:
            let query = search.request?.query ?? search.query
            Label("No matches for “\(query)”. Try a different name or topic.", systemImage: "magnifyingglass")
                .font(AtlasFont.body)
                .foregroundStyle(AtlasColor.muted)
        case .results(let skills):
            skillList(skills, title: skills.count == 1 ? "1 Skill on Skills.sh" : "\(skills.count) Skills on Skills.sh", subtitle: nil)
        }
    }

    private func retryNotice(_ title: String, detail: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: AtlasSpace.m) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(AtlasColor.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                Text(title).font(AtlasFont.rowTitle)
                Text(detail).font(AtlasFont.caption).foregroundStyle(AtlasColor.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Try Again", action: retry).buttonStyle(AtlasButtonStyle()).fixedSize()
        }
        .padding(AtlasSpace.m)
        .atlasCallout()
    }

    private func skillList(_ skills: [DirectorySkill], title: String, subtitle: String?) -> some View {
        let installed = installed
        return AtlasCard {
            LazyVStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(AtlasFont.section)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(AtlasSpace.l)
                ForEach(skills) { skill in
                    resultRow(skill, installedSkill: installed[skill.id.lowercased()])
                    if skill.id != skills.last?.id { AtlasDivider().padding(.horizontal, AtlasSpace.l) }
                }
            }
        }
    }

    private func resultRow(_ skill: DirectorySkill, installedSkill: Skill?) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(skill.name).font(AtlasFont.rowTitle).lineLimit(1).help(skill.name)
                    if installedSkill != nil {
                        Label("Installed", systemImage: "checkmark.circle")
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize()
                    }
                }
                if let author = installedSkill?.author, author.origin == .manifest {
                    Text(author.byline)
                        .font(AtlasFont.caption)
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(1)
                        .help(author.help)
                }
                Text("From \(skill.source)")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
                    .lineLimit(1)
                    .help(skill.source)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Fixed-width columns keep install counts and actions lined up from row to row.
            Group {
                if installedSkill == nil, let count = skill.installs {
                    Text("\(count.formatted(.number.notation(.compactName))) \(count == 1 ? "install" : "installs")")
                        .font(AtlasFont.caption)
                        .monospacedDigit()
                        .foregroundStyle(AtlasColor.muted)
                        .lineLimit(1)
                        .help("\(count.formatted()) installs on Skills.sh")
                }
            }
            .frame(width: 96, alignment: .trailing)

            Group {
                if let installedSkill {
                    Button("Open in Library") { openLibrarySkill(installedSkill.id) }
                        .buttonStyle(AtlasButtonStyle())
                        .accessibilityLabel("Open \(skill.name) in Library")
                } else if skill.canDownload {
                    reviewButton(skill)
                } else if let page = skill.page {
                    Link("View on Skills.sh", destination: page).fixedSize()
                }
            }
            .frame(width: 152, alignment: .trailing)
        }
        .padding(.horizontal, AtlasSpace.l)
        .padding(.vertical, 10)
    }

    private func reviewButton(_ skill: DirectorySkill) -> some View {
        let isDownloading = downloading?.id == skill.id
        return ZStack {
            Button("Review…") {
                downloadFailure = nil
                downloading = skill
            }
            .buttonStyle(AtlasButtonStyle())
            .disabled(downloading != nil)
            .opacity(isDownloading ? 0 : 1)
            .accessibilityHidden(isDownloading)
            .accessibilityLabel("Review \(skill.name)")
            if isDownloading {
                ProgressView().controlSize(.small).accessibilityLabel("Downloading \(skill.name)")
            }
        }
        .fixedSize()
    }

    private func downloadError(_ failure: DownloadFailure) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(failure.message, systemImage: "exclamationmark.triangle")
            if let page = failure.skill.page {
                Link("View \(failure.skill.name) on Skills.sh", destination: page)
            }
        }
        .font(AtlasFont.caption)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func download(_ skill: DirectorySkill) async {
        defer { if downloading?.id == skill.id { downloading = nil } }
        do {
            let package = try await SkillsDirectory.download(skill)
            guard !Task.isCancelled, downloading?.id == skill.id else { return }
            review = ImportRequest(package: package)
        } catch {
            guard !Task.isCancelled, downloading?.id == skill.id else { return }
            downloadFailure = DownloadFailure(skill: skill, message: error.localizedDescription)
        }
    }
}
