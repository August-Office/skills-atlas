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

    func show(_ skill: DirectorySkill) {
        query = skill.page?.absoluteString ?? skill.id
        request = nil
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
    @FocusState private var searchFocused: Bool
    @State private var downloading: DirectorySkill?
    @State private var downloadFailure: DownloadFailure?
    @State private var review: ImportRequest?

    private struct DownloadFailure {
        let skill: DirectorySkill
        let message: String
    }

    private var topics: [String] { DirectorySearch.topics }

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
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasSpace.xl) {
                VStack(alignment: .leading, spacing: AtlasSpace.xs) {
                    Text("Discover")
                        .atlasTitle()
                        .accessibilityAddTraits(.isHeader)
                    Text("Find skills on Skills.sh and review them before installing.")
                        .foregroundStyle(AtlasColor.muted)
                }
                searchBar
                topicShortcuts
                if let failure = downloadFailure {
                    downloadError(failure)
                }
                results
                DiscoverSourcesSection(model: model, openLibrarySkill: openLibrarySkill)
            }
            .frame(maxWidth: 1050, alignment: .leading)
            .padding(AtlasSpace.page)
            .frame(maxWidth: .infinity)
        }
        .background(AtlasColor.canvas)
        .onChange(of: search.query) { _, query in
            if query.isEmpty {
                search.reset()
                downloadFailure = nil
                downloading = nil
            }
        }
        .task { await search.loadPopular() }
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

    private var searchBar: some View {
        HStack(spacing: 8) {
            AtlasSearchField(prompt: "Search by name or topic, or paste a Skills.sh link or npx skills add command",
                             accessibilityTitle: "Search Skills.sh", text: $search.query, focus: $searchFocused)
                .onSubmit(submit)
            Button("Search", action: submit)
                .buttonStyle(AtlasButtonStyle(prominent: true))
                .disabled(!search.canSubmit || downloading != nil)
        }
    }

    private var topicShortcuts: some View {
        VStack(alignment: .leading, spacing: AtlasSpace.s) {
            Text("Browse by Topic").font(AtlasFont.label).accessibilityAddTraits(.isHeader)
            // One row when it fits, otherwise two rows of three. Six fixed columns were wider than
            // the page at the narrowest window and pushed the sidebar off-screen.
            ViewThatFits(in: .horizontal) {
                topicRow(topics)
                VStack(spacing: AtlasSpace.s) {
                    topicRow(Array(topics.prefix(3)))
                    topicRow(Array(topics.dropFirst(3)))
                }
            }
            .disabled(downloading != nil)
        }
    }

    private func topicRow(_ topics: [String]) -> some View {
        HStack(spacing: AtlasSpace.s) {
            ForEach(topics, id: \.self) { topic in
                Button {
                    search.query = topic
                    submit()
                } label: {
                    Text(topic).lineLimit(1).frame(minWidth: 110, maxWidth: .infinity)
                }
                .buttonStyle(AtlasButtonStyle())
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        switch search.status {
        case .idle:
            switch search.popular {
            case .loaded(let skills):
                skillList(skills, title: "Popular on Skills.sh",
                          subtitle: "Choose Review to download a skill and check every file before anything is installed.")
            case .loading, .idle:
                AtlasProgress("Loading popular skills…")
            case .failed:
                Label("Choose Review to download a skill and check every file before anything is installed.",
                      systemImage: "checkmark.shield")
                    .font(AtlasFont.caption)
                    .foregroundStyle(AtlasColor.muted)
            }
        case .loading:
            AtlasProgress("Searching Skills.sh…")
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(AtlasColor.muted)
                .fixedSize(horizontal: false, vertical: true)
        case .results(let skills) where skills.isEmpty:
            Label("No matches. Try a shorter search or a different term.", systemImage: "magnifyingglass")
                .foregroundStyle(AtlasColor.muted)
        case .results(let skills):
            skillList(skills, title: skills.count == 1 ? "1 Skill" : "\(skills.count) Skills", subtitle: nil)
        }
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
                .background(AtlasColor.inset)
                AtlasDivider()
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

    private func submit() {
        guard downloading == nil else { return }
        downloadFailure = nil
        // A pasted `npx skills add …` belongs to Install From a Source, which reads it without running it.
        if SkillsCLICommand.looksLikeCommand(search.query) {
            let sources = SourceBrowser.shared
            sources.address = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
            search.query = ""
            search.reset()
            Task { await sources.listAddress() }
            return
        }
        search.submit()
    }

    private func download(_ skill: DirectorySkill) async {
        defer { if downloading?.id == skill.id { downloading = nil } }
        do {
            let package = try await SkillsDirectory.download(skill)
            guard !Task.isCancelled else { return }
            review = ImportRequest(package: package)
        } catch {
            guard !Task.isCancelled else { return }
            downloadFailure = DownloadFailure(skill: skill, message: error.localizedDescription)
        }
    }
}
