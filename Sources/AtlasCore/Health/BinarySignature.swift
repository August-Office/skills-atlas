import CryptoKit
import Foundation
import Security

/// Verifies a private copy so a file swapped during review cannot poison the content cache.
enum BinarySignature {
    struct Result: Sendable {
        let severity: FindingSeverity
        let description: String
        var signer: String? = nil

        static let unavailable = Result(severity: .warning, description: "Atlas couldn’t read its signature.")
        static let unsigned = Result(severity: .warning, description: "This program is unsigned.")
        static let invalid = Result(severity: .critical, description: "Its signature is invalid or the program was modified after signing.")
    }

    private final class CachedResult: NSObject {
        let result: Result
        init(_ result: Result) { self.result = result }
    }

    private static let cache = Cache()
    // NSCache synchronizes access and can discard entries under memory pressure.
    private final class Cache: @unchecked Sendable {
        let results = NSCache<NSString, CachedResult>()
        init() { results.countLimit = 512 }
    }

    static func inspect(root: URL, path: String, allowNotarizationLookup: Bool) -> Result {
        let manager = FileManager.default
        let scratch = manager.temporaryDirectory.appending(path: "atlas-signature-\(UUID().uuidString)")
        do {
            let (source, size) = try PackageFileReader.openRegularFile(root: root, path: path)
            guard size <= PackageLimits.maxBytes else { return .unavailable }
            try manager.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? manager.removeItem(at: scratch) }
            let copy = scratch.appending(path: "program")
            let digest = try snapshot(source, at: copy)
            let key = (digest + (allowNotarizationLookup ? "|online" : "")) as NSString
            if let cached = cache.results.object(forKey: key) { return cached.result }
            let result = inspect(copy, allowNotarizationLookup: allowNotarizationLookup)
            cache.results.setObject(CachedResult(result), forKey: key)
            return result
        } catch {
            return .unavailable
        }
    }

    /// Hashes the bytes sent to Security, with bounded memory even for a large executable.
    private static func snapshot(_ source: FileHandle, at file: URL) throws -> String {
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let destination = try FileHandle(forWritingTo: file)
        var hash = SHA256()
        var total: Int64 = 0
        while let bytes = try source.read(upToCount: 64 * 1024), !bytes.isEmpty {
            total += Int64(bytes.count)
            guard total <= PackageLimits.maxBytes else { throw PackageFileReader.Failure.tooLarge(total) }
            try destination.write(contentsOf: bytes)
            hash.update(data: bytes)
        }
        try destination.close()
        return hash.finalize().hex
    }

    /// Only statuses that mean a signature exists and doesn't hold count as invalid. Files Security
    /// can't treat as code at all (object files, debug symbols) aren't evidence of tampering.
    static func classify(_ status: OSStatus) -> Result {
        switch status {
        case errSecCSUnsigned:
            return .unsigned
        case errSecCSSignatureFailed, errSecCSSignatureInvalid, errSecCSBadResource, errSecCSResourcesInvalid,
             errSecCSResourceRulesInvalid, errSecCSBadMainExecutable, errSecCSSignatureNotVerifiable,
             errSecCSInfoPlistFailed, errSecCSResourceDirectoryFailed, errSecCSResourcesNotSealed,
             errSecCSResourcesNotFound, errSecCSSignatureUntrusted:
            return .invalid
        default:
            return .unavailable
        }
    }

    private static func inspect(_ file: URL, allowNotarizationLookup: Bool) -> Result {
        var staticCode: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(file as CFURL, [], &staticCode)
        guard created == errSecSuccess, let staticCode else { return classify(created) }

        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate).union(.noNetworkAccess)
        var error: Unmanaged<CFError>?
        let validity = SecStaticCodeCheckValidityWithErrors(staticCode, flags, nil, &error)
        error?.release()
        guard validity == errSecSuccess else { return classify(validity) }

        var signingInformation: CFDictionary?
        let infoFlags = SecCSFlags(rawValue: kSecCSSigningInformation)
        let status = SecCodeCopySigningInformation(staticCode, infoFlags, &signingInformation)
        guard status == errSecSuccess, let info = signingInformation as? [String: Any] else {
            return .unavailable
        }
        let signatureFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if signatureFlags & SecCodeSignatureFlags.adhoc.rawValue != 0 {
            return Result(severity: .warning, description: "It is ad hoc signed and has no verified publisher.")
        }

        let team = (info[kSecCodeInfoTeamIdentifier as String] as? String).flatMap {
            $0.wholeMatch(of: /[A-Z0-9]{10}/) == nil ? nil : $0
        }
        let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate]
        let name = certificates?.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }.map(Evidence.sanitize)
        let signer = team.map { team in
            guard let name, !name.isEmpty else { return "Team \(team)" }
            return name.hasSuffix("(\(team))") ? name : "\(name) (\(team))"
        } ?? name

        // Check every slice against the same team before naming a Developer ID signer.
        if let team {
            let developerID = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
                + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
            if matches(developerID, code: staticCode, flags: flags) {
                let signed = "Signed by \(signer ?? "Developer ID team \(team)")"
                // A standalone binary cannot carry a stapled ticket, so macOS may look it up.
                let notarizationFlags = allowNotarizationLookup
                    ? flags.subtracting(.noNetworkAccess).union(SecCSFlags(rawValue: kSecCSAllowNetworkAccess))
                    : flags
                if matches(developerID + " and notarized", code: staticCode, flags: notarizationFlags) {
                    return Result(severity: .info, description: signed + " and notarized by Apple.", signer: signer)
                }
                return Result(severity: .warning, description: signed + ". macOS couldn’t verify Apple notarization.", signer: signer)
            }
        }
        if matches("anchor apple", code: staticCode, flags: flags) {
            return Result(severity: .warning, description: "This program is signed by Apple.", signer: signer ?? "Apple")
        }
        return Result(severity: .warning,
                      description: "It has a valid signature. Atlas couldn’t verify a single Developer ID publisher for it.",
                      signer: signer)
    }

    private static func matches(_ expression: String, code: SecStaticCode, flags: SecCSFlags) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(expression as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
