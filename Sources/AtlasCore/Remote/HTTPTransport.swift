import Foundation

/// Sends one HTTP request and returns the body, capped at `limit` bytes.
///
/// Every remote source goes through a transport, so tests can replace the network entirely and the
/// app has one place that enforces HTTPS, allowed hosts, timeouts and response-size limits.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse)
}

/// The production transport: an ephemeral `URLSession` (no cookies, no shared cache) that only
/// follows redirects to HTTPS hosts on an allowlist.
public struct URLSessionTransport: HTTPTransport {
    let session: URLSession

    public init(allowedHosts: Set<String> = URLSessionTransport.defaultHosts, timeout: TimeInterval = 20) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 4
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration, delegate: Redirects(hosts: allowedHosts), delegateQueue: nil)
    }

    public static let defaultHosts: Set<String> = [
        "api.github.com", "raw.githubusercontent.com", "codeload.github.com", "github.com",
        "objects.githubusercontent.com", "skills.sh", "www.skills.sh"
    ]

    public func send(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        try FixtureMode.requireNetwork()
        guard request.url?.scheme?.lowercased() == "https" else {
            throw AtlasError("Atlas only downloads over HTTPS.")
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
        let hosts: Set<String>
        init(hosts: Set<String>) { self.hosts = hosts }

        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            guard let url = request.url, url.scheme == "https", hosts.contains(url.host?.lowercased() ?? "") else {
                return completionHandler(nil)
            }
            // Never carry credentials to another host.
            var next = request
            if url.host?.lowercased() != task.originalRequest?.url?.host?.lowercased() {
                next.setValue(nil, forHTTPHeaderField: "Authorization")
            }
            completionHandler(next)
        }
    }
}

let atlasUserAgent = "SkillsAtlas/1.0 (macOS; +https://github.com)"
