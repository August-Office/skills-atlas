import AppKit
import AtlasCore
import SwiftUI

struct SkillAuthor: Equatable {
    enum Origin { case manifest, source }

    let name: String
    let origin: Origin
    /// The author's GitHub account, when the name is one: the source's owner, or a SKILL.md credit
    /// that matches it. Atlas never guesses an account from a credited name alone.
    let login: String?

    /// The author's profile page on GitHub.
    var profile: URL? { login.flatMap { URL(string: "https://github.com/\($0)") } }

    var byline: String {
        origin == .manifest ? "By \(name)" : "Published by \(name)"
    }

    var help: String {
        switch origin {
        case .manifest: "Credited in SKILL.md"
        case .source: "Owner of the source this copy was installed from"
        }
    }
}

extension SkillLocation {
    var author: SkillAuthor? {
        let owner = (provenance.flatMap(GitHubReference.init) ?? directorySkill.flatMap({ GitHubReference($0.source) }))?.owner
        if let name = manifest.author {
            let login = owner.flatMap { $0.caseInsensitiveCompare(name) == .orderedSame ? $0 : nil }
            return SkillAuthor(name: name, origin: .manifest, login: login)
        }
        if let owner {
            return SkillAuthor(name: owner, origin: .source, login: owner)
        }
        return nil
    }
}

extension Skill {
    var author: SkillAuthor? {
        let credits = activeLocations.compactMap(\.author)
        let declared = credits.filter { $0.origin == .manifest }
        let candidates = declared.isEmpty ? credits : declared
        guard let first = candidates.first,
              candidates.allSatisfy({ $0.name.caseInsensitiveCompare(first.name) == .orderedSame }) else { return nil }
        // Any copy that ties the credit to a GitHub account is enough to show its profile.
        return candidates.first { $0.login != nil } ?? first
    }
}

/// GitHub profiles of skill authors, kept for the rest of the launch. Only the inspector asks GitHub:
/// list rows pass `allowNetwork: false` and show what memory or `AuthorCache` on disk already holds, so
/// scrolling a long list never spends the 60-an-hour quota that update checks and Discover share.
/// Profiles fetched in the last day and avatars come from disk, so an author seen recently costs no
/// request after a relaunch. Turned off with Settings → Show Author Profiles.
@MainActor
@Observable
final class AuthorProfiles {
    static let shared = AuthorProfiles()
    static let settingKey = "showAuthorProfiles"

    /// How long a failed lookup waits before Atlas asks GitHub again, unless GitHub said when its
    /// quota resets.
    static let retryDelay: TimeInterval = 10 * 60

    enum Entry {
        case loading
        case loaded(GitHubProfile, avatar: NSImage?)
        case unavailable
    }

    /// What Atlas knows about one account so far.
    private struct State {
        var profile: GitHubProfile?
        /// Fetched from GitHub in the last day. A stale profile from disk is still shown.
        var isFresh = false
        var avatar: NSImage?
        /// The avatar was loaded, or the profile has none. A miss or a failed download stays unsettled
        /// so a later load fetches it.
        var avatarSettled = false
        /// Memory was filled from disk once; rows don't read the same files again on every scroll.
        var readDisk = false
        /// GitHub isn't asked again before this, after a failed lookup.
        var retryAt: Date?
    }

    private var states: [String: State] = [:]
    /// One lookup per account, shared by every view that asks for it. It isn't tied to any one view,
    /// so a row or card disappearing doesn't cancel a load another view is waiting on.
    private var inFlight: [String: Task<Void, Never>] = [:]

    func entry(for login: String) -> Entry? {
        let key = login.lowercased()
        let state = states[key]
        if let profile = state?.profile { return .loaded(profile, avatar: state?.avatar) }
        if inFlight[key] != nil { return .loading }
        return state?.retryAt != nil ? .unavailable : nil
    }

    /// The avatar already in memory for `login`. Never starts a lookup.
    func loadedAvatar(for login: String) -> NSImage? {
        if case .loaded(_, let image) = entry(for: login) { image } else { nil }
    }

    /// Fills in `login`'s profile and avatar. With `allowNetwork` false only memory and disk are used.
    func load(_ login: String, allowNetwork: Bool = true) async {
        guard GitHubProfile.isValidLogin(login) else { return }
        let key = login.lowercased()
        // Wait for a lookup already running, then see whether anything is still missing: a disk-only
        // read started by a row leaves the network part to the inspector.
        while let running = inFlight[key] { await running.value }
        guard needsWork(states[key] ?? State(), allowNetwork: allowNetwork) else { return }
        let task = Task {
            await self.fill(key, allowNetwork: allowNetwork)
            self.inFlight[key] = nil
        }
        inFlight[key] = task
        await task.value
    }

    private func needsWork(_ state: State, allowNetwork: Bool) -> Bool {
        if !state.readDisk { return true }
        guard allowNetwork, !(state.isFresh && state.avatarSettled) else { return false }
        return (state.retryAt ?? .distantPast) <= .now
    }

    private func fill(_ key: String, allowNetwork: Bool) async {
        var state = states[key] ?? State()
        if !state.readDisk {
            state.readDisk = true
            if state.profile == nil, let stored = await AuthorCache.profiles.profile(key) {
                AuthorCache.log.debug("Profile of \(key, privacy: .public) read from disk")
                state.profile = stored.profile
                state.isFresh = stored.isFresh
            }
            if let profile = state.profile, !state.avatarSettled {
                apply(await AuthorCache.avatar(of: profile, size: Self.avatarSize, cachedOnly: true), to: &state, network: false)
            }
            states[key] = state
        }
        guard allowNetwork, (state.retryAt ?? .distantPast) <= .now else { return }

        if !state.isFresh {
            // Don't spend a request GitHub is sure to refuse; the quota is shared with update checks.
            if let limit = await RemoteAccess.client.rateLimit, limit.remaining == 0, limit.reset > .now {
                state.retryAt = limit.reset
                states[key] = state
                return
            }
            do {
                let profile = try await RemoteAccess.client.profile(key)
                // A reply for another account (a renamed one, say) isn't the credited author.
                guard profile.login.caseInsensitiveCompare(key) == .orderedSame else { throw URLError(.badServerResponse) }
                AuthorCache.log.debug("Profile of \(key, privacy: .public) fetched from GitHub")
                await AuthorCache.profiles.store(profile, for: key)
                if profile.avatarURL != state.profile?.avatarURL {
                    state.avatar = nil
                    state.avatarSettled = false
                }
                state.profile = profile
                state.isFresh = true
                state.retryAt = nil
            } catch {
                AuthorCache.log.debug("Profile of \(key, privacy: .public) unavailable: \(error.localizedDescription, privacy: .public)")
                state.retryAt = Self.retryDate(after: error)
            }
            states[key] = state
        }

        if let profile = state.profile, !state.avatarSettled, (state.retryAt ?? .distantPast) <= .now {
            apply(await AuthorCache.avatar(of: profile, size: Self.avatarSize, cachedOnly: false), to: &state, network: true)
            states[key] = state
        }
    }

    private func apply(_ lookup: AuthorCache.AvatarLookup, to state: inout State, network: Bool) {
        switch lookup {
        case .found(let image):
            state.avatar = image
            state.avatarSettled = true
        case .none:
            state.avatarSettled = true
        case .notLoaded:
            // Not on disk is expected for a row; a failed download waits like a failed profile.
            if network { state.retryAt = .now + Self.retryDelay }
        }
    }

    /// When GitHub said the quota resets, wait until then; otherwise a fixed delay.
    private static func retryDate(after error: any Error) -> Date {
        if let limited = error as? GitHubRateLimitError {
            if let reset = limited.rateLimit?.reset, reset > .now { return reset }
            if let wait = limited.retryAfter { return .now + wait }
        }
        return .now + retryDelay
    }

    /// 2x the largest size shown, for Retina.
    private static let avatarSize = 112
}

/// A round GitHub avatar, or a neutral circle with the author's initial while it loads or when
/// there isn't one.
struct AuthorAvatar: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let image: NSImage?
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().fill(AtlasColor.fill)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                let initialsSize: AtlasFont.Size = if size < 24 { .compact }
                                                   else if size < 40 { .detail }
                                                   else { .heading }
                Text(name.prefix(1).uppercased())
                    .font(AtlasFont.sans(initialsSize, weight: .semibold))
                    .foregroundStyle(AtlasColor.muted)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        // Photos get a 1 pt inset edge in pure black or white at 10%: a tinted grey shows as a coloured
        // fringe on the image. The initial's disc is flat fill and needs no edge.
        .overlay {
            if image != nil {
                Circle().strokeBorder(colorScheme == .dark ? Color.white.opacity(0.1) : Color.black.opacity(0.1), lineWidth: 1)
            }
        }
        .animation(AtlasMotion.easeOut(0.2), value: image != nil)
        .accessibilityHidden(true)
    }
}

/// The Overview's Author card: avatar, name, bio and what the account has published on GitHub.
struct AuthorCard: View {
    let author: SkillAuthor
    @State private var profiles = AuthorProfiles.shared
    @AppStorage(AuthorProfiles.settingKey) private var showProfiles = true

    var body: some View {
        DetailGroup(title: "Author") {
            HStack(alignment: .top, spacing: AtlasSpace.m) {
                AuthorAvatar(name: author.name, image: avatar, size: 52)
                VStack(alignment: .leading, spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(profile?.displayName ?? author.name).font(AtlasFont.rowTitle)
                        Text(subtitle)
                            .font(AtlasFont.caption)
                            .foregroundStyle(AtlasColor.muted)
                            .help(author.help)
                    }
                    if let bio = profile?.bio?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty {
                        Text(bio)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    if !facts.isEmpty {
                        Text(facts.joined(separator: " · "))
                            .font(AtlasFont.metadata)
                            .foregroundStyle(AtlasColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if author.profile != nil || profile?.website != nil {
                        HStack(spacing: AtlasSpace.s) {
                            if let page = profile?.pageURL ?? author.profile {
                                Link(destination: page) { Label("View on GitHub", systemImage: "arrow.up.forward") }
                            }
                            if let site = profile?.website {
                                Link(destination: site) {
                                    Label(Self.shortHost(site), systemImage: "link").lineLimit(1).truncationMode(.middle)
                                }
                                .help(site.absoluteString)
                            }
                        }
                        .buttonStyle(AtlasButtonStyle())
                        .padding(.top, 4)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .task(id: showProfiles ? author.login : nil) {
            if showProfiles, let login = author.login { await profiles.load(login) }
        }
    }

    private var loaded: (GitHubProfile, NSImage?)? {
        guard showProfiles, let login = author.login, case .loaded(let profile, let avatar) = profiles.entry(for: login) else { return nil }
        return (profile, avatar)
    }

    private var profile: GitHubProfile? { loaded?.0 }
    private var avatar: NSImage? { loaded?.1 }

    private static func shortHost(_ url: URL) -> String {
        let host = url.host() ?? "Website"
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var subtitle: String {
        if let profile { return "@\(profile.login)" + (profile.isOrganization ? " · Organization" : "") }
        return author.origin == .manifest ? "Credited in SKILL.md" : "Owner of the source"
    }

    private var facts: [String] {
        guard let profile else { return [] }
        var facts: [String] = []
        if let company = profile.company?.trimmingCharacters(in: .whitespaces), !company.isEmpty { facts.append(company) }
        if let place = profile.location?.trimmingCharacters(in: .whitespaces), !place.isEmpty { facts.append(place) }
        if let followers = profile.followers {
            facts.append("\(followers.formatted(.number.notation(.compactName))) \(followers == 1 ? "follower" : "followers")")
        }
        if let repos = profile.publicRepos {
            facts.append("\(repos.formatted()) public \(repos == 1 ? "repository" : "repositories")")
        }
        return facts
    }
}
