import Foundation

/// One group of checks Atlas ran, listed so a clean result can say exactly what was checked.
public struct SecurityCheck: Identifiable, Hashable, Sendable {
    public let id: FindingCategory
    public let title: String
    public let summary: String

    public static let all: [SecurityCheck] = [
        SecurityCheck(id: .manifest, title: "SKILL.md format",
                      summary: "Frontmatter, name and description against the Agent Skills specification."),
        SecurityCheck(id: .references, title: "Referenced files",
                      summary: "Files the instructions link to or mention under scripts/, references/ and assets/."),
        SecurityCheck(id: .package, title: "Package contents",
                      summary: "Links, special files, hidden files, compiled programs and Mach-O signatures, archives and executables outside scripts/."),
        SecurityCheck(id: .scripts, title: "Script patterns",
                      summary: "Download-and-run, decode-and-run, destructive deletes, persistence, credential access, drop services, sudo, Gatekeeper changes and encoded blobs."),
        SecurityCheck(id: .promptInjection, title: "Prompt injection",
                      summary: "Requests to ignore rules, conceal actions, skip approval, disable safeguards or send secrets. Also checks for hidden comments and characters that hide or reorder text."),
        SecurityCheck(id: .permissions, title: "Requested permissions",
                      summary: "Shell, file editing and network access granted by allowed-tools, plus model overrides and hooks."),
        SecurityCheck(id: .size, title: "Size",
                      summary: "Package size and file count, and files too large to read."),
    ]
}

/// The result of reviewing one package. It describes what static checks found; it never says a
/// skill is safe.
public struct SecurityReview: Sendable {
    public let folder: URL
    /// Fingerprint of the package that was reviewed, or nil when it's over the hashing limits.
    public let fingerprint: String?
    /// Every finding, most severe first.
    public let findings: [Finding]
    /// Checks that ran. A review with no findings means only that none of these matched.
    public let checks: [SecurityCheck]
    /// Limits of this review, such as files Atlas didn't read.
    public let notes: [String]

    public var highestSeverity: FindingSeverity? { findings.highestSeverity }
    public func findings(in category: FindingCategory) -> [Finding] { findings.filter { $0.category == category } }
    public func count(_ severity: FindingSeverity) -> Int { findings.count { $0.severity == severity } }

    /// A one-line summary. With no findings it says "No issues found by these checks", never "safe".
    public var summary: String {
        guard !findings.isEmpty else { return "No issues found by these checks." }
        let parts = FindingSeverity.allCases.reversed().compactMap { severity -> String? in
            let count = count(severity)
            guard count > 0 else { return nil }
            return switch severity {
            case .critical: "\(count) critical \(count == 1 ? "finding" : "findings")"
            case .warning: "\(count) \(count == 1 ? "warning" : "warnings")"
            case .info: "\(count) \(count == 1 ? "note" : "notes")"
            }
        }
        return parts.joined(separator: ", ")
    }

    /// What static checks can't do. Show this next to every review.
    public static let limitations = "Atlas looks for known patterns and can’t prove a skill is safe. A script can download different code each time it runs. Read scripts before letting an agent run them."
}

/// Everything Atlas works out about one package. Content-addressed, so it's cached by fingerprint.
struct PackageAnalysis: Sendable {
    let findings: [Finding]
    let notes: [String]
    let fingerprint: String?
    let unscannedScriptPaths: Set<String>

    static func analyze(folder: URL, checkFolderName: Bool = true, allowNotarizationLookup: Bool = false) throws -> PackageAnalysis {
        let inventory = try PackageScanner.inventory(of: folder)
        return analyze(folder: folder, inventory: inventory, checkFolderName: checkFolderName,
                       allowNotarizationLookup: allowNotarizationLookup)
    }

    static func analyze(folder: URL, inventory: PackageInventory, checkFolderName: Bool = true,
                        allowNotarizationLookup: Bool = false) -> PackageAnalysis {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let contents = PackageContents.read(root: root, inventory: inventory)
        let manifestData: Data? = inventory.entries.first { $0.path == "SKILL.md" && $0.kind == .file }.flatMap { entry in
            entry.size <= PackageFileReader.manifestLimit ? try? PackageFileReader.manifestData(in: root) : nil
        }
        // Agents read the folder name they see, which for a link is the link's own name.
        let folderName = checkFolderName ? folder.standardizedFileURL.lastPathComponent : nil
        let paths = Set(inventory.entries.map(\.path))
        let manifest = ManifestValidator.validate(manifestData, folderName: folderName, paths: paths)
        var findings = manifest.findings
        findings += SecurityScanner.permissionFindings(manifest)
        findings += SecurityScanner.packageFindings(inventory, root: root, contents: contents,
                                                   allowNotarizationLookup: allowNotarizationLookup)
        findings += SecurityScanner.textFindings(contents)

        var notes: [String] = []
        let unread = contents.classes.filter { $0.value == .binary || $0.value == .unreadable }.count
        if unread > 0 {
            notes.append("\(unread) file\(unread == 1 ? "" : "s") that aren’t text (such as images or fonts) weren’t read.")
        }
        if !contents.skippedForSize.isEmpty {
            notes.append("\(contents.skippedForSize.count) file\(contents.skippedForSize.count == 1 ? " was" : "s were") too large to read.")
        }
        if inventory.limitMessage != nil {
            notes.append("Atlas stopped listing files at its package limits, so some files weren’t checked.")
        }
        if !inventory.excluded.isEmpty {
            notes.append("Atlas skipped \(inventory.excluded.count) excluded item\(inventory.excluded.count == 1 ? "" : "s") (.git, .DS_Store, __MACOSX), which it never installs.")
        }
        return PackageAnalysis(findings: findings.normalized(), notes: notes, fingerprint: inventory.fingerprint,
                               unscannedScriptPaths: Set(contents.classes.compactMap {
                                   $0.key.hasPrefix("scripts/") && $0.value != .text ? $0.key : nil
                               }))
    }

    func review(folder: URL) -> SecurityReview {
        SecurityReview(folder: folder, fingerprint: fingerprint, findings: findings, checks: SecurityCheck.all, notes: notes)
    }
}

extension Library {
    /// Reviews a package folder with static checks: SKILL.md format, referenced files, package
    /// contents, script and prompt-injection patterns, requested permissions and size.
    ///
    /// Use it for installed copies and for a staged package before install. Atlas only reads the
    /// files; it never runs scripts or acts on instructions in them. Pass `checkFolderName: false`
    /// for a staged download whose folder name isn't the skill's name yet.
    public func securityReview(folder: URL, checkFolderName: Bool = true) throws -> SecurityReview {
        try PackageAnalysis.analyze(folder: folder, checkFolderName: checkFolderName,
                                    allowNotarizationLookup: allowNotarizationLookup).review(folder: folder)
    }
}

extension Library {
    /// Reviews a downloaded package before it's installed. Writes it to a private temporary folder
    /// that's removed afterwards; nothing in the package is opened or run.
    public func securityReview(package: DirectoryPackage) throws -> SecurityReview {
        let scratch = FileManager.default.temporaryDirectory
            .appending(path: "skills-atlas-review-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let folder = scratch.appending(path: package.manifest.name, directoryHint: .isDirectory)
        try package.write(to: folder)
        return try securityReview(folder: folder, checkFolderName: false)
    }
}
