import Foundation

/// Sends one HTTP request and returns the body, capped at `limit` bytes.
///
/// Every remote source goes through a transport, so tests can replace the network entirely and the
/// app has one place that enforces HTTPS, allowed hosts, timeouts and response-size limits.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse)
}

/// Which redirects a transport follows. Redirects never leave HTTPS, and an `Authorization`
/// header is dropped whenever one changes origin.
public enum RedirectPolicy: Sendable {
    /// Only to these hosts.
    case hosts(Set<String>)
    /// To the original HTTPS host and port only, without embedded credentials.
    case sameOrigin
    /// To any HTTPS host. For sources that never send credentials and whose first request can
    /// already go to any host the publisher names, such as a website's discovery index.
    case anyHTTPS

    func permits(from source: URL?, to url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return false }
        switch self {
        case .hosts(let hosts): return hosts.contains(host)
        case .sameOrigin:
            return source?.scheme?.lowercased() == "https" && host == source?.host()?.lowercased()
                && (source?.port ?? 443) == (url.port ?? 443)
        case .anyHTTPS: return true
        }
    }
}

/// The production transport: an ephemeral `URLSession` (no cookies, no shared cache) that follows
/// redirects only as its `RedirectPolicy` allows.
public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(redirects: RedirectPolicy = .hosts(URLSessionTransport.defaultHosts), timeout: TimeInterval = 20,
                resourceTimeout: TimeInterval? = nil) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = resourceTimeout ?? timeout * 4
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: Redirects(policy: redirects), delegateQueue: nil)
    }

    public static let defaultHosts: Set<String> = [
        "api.github.com", "raw.githubusercontent.com", "codeload.github.com", "github.com",
        "objects.githubusercontent.com", "skills.sh", "www.skills.sh"
    ]

    public func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        try FixtureMode.requireNetwork()
        guard let url = request.url, RedirectPolicy.anyHTTPS.permits(from: nil, to: url) else {
            throw AtlasError("Atlas needs an HTTPS download URL without embedded credentials.")
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw AtlasError("Atlas couldn’t read the server’s reply. Try again.")
        }
        let sizeError = AtlasError("The download is larger than \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)), so Atlas stopped it.")
        guard response.expectedContentLength <= Int64(limit) else { throw sizeError }
        var data = Data()
        data.reserveCapacity(Int(min(max(response.expectedContentLength, 0), Int64(limit))))
        for try await byte in bytes {
            guard data.count < limit else { throw sizeError }
            data.append(byte)
        }
        try Task.checkCancellation()
        return (data, response)
    }

    private final class Redirects: NSObject, URLSessionTaskDelegate, Sendable {
        let policy: RedirectPolicy
        init(policy: RedirectPolicy) { self.policy = policy }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let url = request.url, policy.permits(from: task.originalRequest?.url, to: url) else {
                return completionHandler(nil)
            }
            // Ports are part of the origin, even when the DNS name stays the same.
            var next = request
            if !RedirectPolicy.sameOrigin.permits(from: task.originalRequest?.url, to: url) {
                next.setValue(nil, forHTTPHeaderField: "Authorization")
            }
            completionHandler(next)
        }
    }
}

let atlasUserAgent = "SkillsAtlas/1.0 (macOS; +https://github.com)"
