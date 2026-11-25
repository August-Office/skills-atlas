import AppKit
import AtlasCore
import Foundation
import Nuke
import os

/// Author profiles and avatars kept in ~/Library/Caches/Skills Atlas, so an author seen in the last day
/// costs no request after a relaunch. macOS may empty the folder whenever it likes; Atlas then just asks
/// GitHub again.
enum AuthorCache {
    static let folder = URL.cachesDirectory.appending(path: "Skills Atlas", directoryHint: .isDirectory)
    static let profiles = AuthorProfileStore(folder: folder.appending(path: "Profiles", directoryHint: .isDirectory))
    static let log = Logger(subsystem: "com.augustoffice.SkillsAtlas", category: "authors")

    /// Avatar files, trimmed by Nuke to the most recently used 20 MB (a 112 px avatar is a few KB).
    private static let avatarData: DataCache? = {
        let cache = try? DataCache(path: folder.appending(path: "Avatars", directoryHint: .isDirectory))
        cache?.sizeLimit = 20 * 1024 * 1024
        if let cache {
            // Nuke batches writes for a second; flush on quit so avatars fetched just before aren't lost.
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
                cache.flush()
            }
        }
        return cache
    }()

    /// Loads avatars the way the rest of Atlas goes online: an ephemeral session with no cookies and no
    /// URL cache, HTTPS to GitHub's avatar host only, never with the GitHub token. The disk cache is
    /// Nuke's, holding the image bytes exactly as GitHub sent them.
    static let avatars: ImagePipeline = {
        let session = URLSessionConfiguration.ephemeral
        session.httpCookieStorage = nil
        session.httpShouldSetCookies = false
        session.urlCache = nil
        session.requestCachePolicy = .reloadIgnoringLocalCacheData
        session.timeoutIntervalForRequest = 20
        session.timeoutIntervalForResource = 80
        let loader = DataLoader(configuration: session, validate: validate)
        loader.delegate = AvatarRedirects()
        var configuration = ImagePipeline.Configuration(dataLoader: loader)
        configuration.dataCache = avatarData
        // AuthorProfiles already holds each decoded image for the launch.
        configuration.imageCache = nil
        return ImagePipeline(configuration: configuration)
    }()

    enum AvatarLookup {
        case found(NSImage)
        /// The profile has no avatar Atlas would load.
        case none
        /// Not on disk (with `cachedOnly`), or the download failed.
        case notLoaded
    }

    /// An avatar from disk when Atlas has it, otherwise from GitHub unless `cachedOnly`.
    static func avatar(of profile: GitHubProfile, size: Int, cachedOnly: Bool) async -> AvatarLookup {
        guard let url = profile.avatarURL(size: size) else { return .none }
        if FixtureMode.isActive { return .notLoaded }
        let request = ImageRequest(url: url, options: cachedOnly ? [.returnCacheDataDontLoad] : [])
        guard let image = try? await avatars.image(for: request) else { return .notLoaded }
        return .found(image)
    }

    private static func isAvatarHost(_ url: URL?) -> Bool {
        url?.scheme?.lowercased() == "https" && url?.host?.lowercased() == GitHubProfile.avatarHost
    }

    /// Avatars are a few KB; anything past this is not a profile picture.
    static let maxAvatarBytes: Int64 = 1024 * 1024

    /// Only a successful reply from the avatar host that doesn't announce an implausible size. A reply
    /// of unknown length (-1) passes here and is capped as it arrives, in `AvatarRedirects`.
    @Sendable private static func validate(_ response: URLResponse) -> (any Error)? {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, isAvatarHost(http.url),
              http.expectedContentLength <= maxAvatarBytes else { return URLError(.badServerResponse) }
        return nil
    }

    /// Follows a redirect only when it stays on the avatar host over HTTPS, and stops a download once
    /// it passes `maxAvatarBytes`, whatever length the reply claimed.
    private final class AvatarRedirects: NSObject, URLSessionDataDelegate, Sendable {
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if dataTask.countOfBytesReceived > AuthorCache.maxAvatarBytes { dataTask.cancel() }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(AuthorCache.isAvatarHost(request.url) ? request : nil)
        }
    }
}

/// Profiles as GitHub returned them, one small JSON file per account with the time it was fetched.
/// Only successful lookups are written, so an account that was missing or a request that failed is
/// asked about again on the next launch.
actor AuthorProfileStore {
    private struct Record: Codable {
        let fetchedAt: Date
        let profile: GitHubProfile
    }

    /// How long a stored profile is used before GitHub is asked again.
    static let maxAge: TimeInterval = 24 * 60 * 60

    let folder: URL

    init(folder: URL) { self.folder = folder }

    /// The stored profile for `login`, and whether it was fetched in the last day. A stale one is still
    /// worth showing until GitHub can be asked again.
    func profile(_ login: String, now: Date = .now) -> (profile: GitHubProfile, isFresh: Bool)? {
        guard let file = file(for: login), let data = try? Data(contentsOf: file),
              let record = try? Self.decoder.decode(Record.self, from: data),
              // A file renamed or written by hand mustn't put one account's profile under another's name.
              record.profile.login.caseInsensitiveCompare(login) == .orderedSame else { return nil }
        let age = now.timeIntervalSince(record.fetchedAt)
        // A negative age means the clock moved back; don't trust the date.
        return (record.profile, age >= 0 && age < Self.maxAge)
    }

    func store(_ profile: GitHubProfile, for login: String, at date: Date = .now) {
        guard let file = file(for: login), let data = try? Self.encoder.encode(Record(fetchedAt: date, profile: profile)) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        } catch {
            AuthorCache.log.error("Couldn’t store the profile of \(login, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Logins are checked before they become file names, so a stray name can't reach outside the folder.
    private func file(for login: String) -> URL? {
        guard GitHubProfile.isValidLogin(login) else { return nil }
        return folder.appending(path: login.lowercased() + ".json", directoryHint: .notDirectory)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
