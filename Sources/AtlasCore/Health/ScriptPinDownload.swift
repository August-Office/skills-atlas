import Foundation

/// Fetches bytes for a script pin preview, which still validates the returned text.
public protocol HealthScriptDownloading: Sendable {
    func download(from url: URL) async throws -> Data
}

public struct HealthScriptDownloader: HealthScriptDownloading {
    static let maxBytes = 1_000_000

    public init() {}

    public func download(from url: URL) async throws -> Data {
        guard Self.isHTTPS(url) else { throw AtlasError("Atlas can only download scripts over HTTPS.") }
        let transport = URLSessionTransport(redirects: .sameOrigin, timeout: 5, resourceTimeout: 5)
        defer { transport.session.invalidateAndCancel() }
        let (data, response) = try await transport.send(URLRequest(url: url), limit: Self.maxBytes)
        guard let finalURL = response.url, RedirectPolicy.sameOrigin.permits(from: url, to: finalURL),
              (200..<300).contains(response.statusCode), response.statusCode != 206 else {
            throw AtlasError("Atlas couldn’t download the script. The server must return it over HTTPS from the same host.")
        }
        if let type = response.mimeType, !type.hasPrefix("text/"),
           !["application/x-sh", "application/x-shellscript", "application/octet-stream"].contains(type) {
            throw Self.notText
        }

        return data
    }

    static func isHTTPS(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host()?.isEmpty == false
            && url.user == nil && url.password == nil
    }

    static let tooLarge = AtlasError("The script is larger than 1 MB.")
    static let notText = AtlasError("The download must be a UTF-8 text script.")

    static func scriptText(_ data: Data) throws -> String {
        guard data.count <= maxBytes else { throw tooLarge }
        guard let text = HealthFixPlanner.decode(data), !text.hasPrefix("\u{FEFF}"),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where: {
                  $0.properties.generalCategory == .control && $0 != "\t" && $0 != "\n" && $0 != "\r"
              }) else { throw notText }
        let start = text.prefix(100).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !start.hasPrefix("<!doctype"), !start.hasPrefix("<html"), !start.hasPrefix("<?xml") else { throw notText }
        return text
    }
}
