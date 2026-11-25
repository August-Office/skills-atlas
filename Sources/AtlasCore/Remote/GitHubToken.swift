import Foundation
import Security

/// A GitHub token kept in the login Keychain as a generic password. Atlas never writes it to files
/// or logs, and only sends it to api.github.com (redirects to other hosts drop it).
public struct KeychainGitHubToken: GitHubTokenProvider {
    let service: String
    let account: String

    public init(service: String = "Skills Atlas GitHub token", account: String = "api.github.com") {
        self.service = service
        self.account = account
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    public func token() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty
        else { return nil }
        return token
    }

    /// Whether a token is saved, without reading it. The secret stays in the Keychain.
    public var isSaved: Bool {
        var query = query
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    public func save(_ token: String) throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.count <= 512, token.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else {
            throw AtlasError("That doesn’t look like a GitHub token.")
        }
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw AtlasError("Atlas couldn’t save the token in the Keychain (\(added)).") }
        } else if status != errSecSuccess {
            throw AtlasError("Atlas couldn’t save the token in the Keychain (\(status)).")
        }
    }

    public func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AtlasError("Atlas couldn’t remove the token from the Keychain (\(status)).")
        }
    }
}
