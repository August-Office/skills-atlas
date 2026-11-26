import Foundation

/// How much attention a finding needs.
///
/// - `info`: worth knowing, nothing to fix unless it surprises you.
/// - `warning`: likely a problem, or something that deserves a careful read before trusting the skill.
/// - `critical`: a pattern strongly associated with harmful skills. Read the file before using the skill.
public enum FindingSeverity: Int, Comparable, Codable, Sendable, CaseIterable {
    case info, warning, critical

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .info: "Info"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }

    /// One step lower, used when a pattern appears in documentation rather than in code that runs.
    var softened: Self { Self(rawValue: max(0, rawValue - 1)) ?? .info }
}

/// The group a rule belongs to. The UI can show one section per category.
public enum FindingCategory: String, Codable, Sendable, CaseIterable {
    case manifest, references, package, scripts, promptInjection, permissions, size
}

/// Every rule Atlas checks. Raw values are stable and part of each finding's ID.
public enum FindingRule: String, Codable, Sendable, CaseIterable {
    // Manifest (Agent Skills specification)
    case manifestNotUTF8 = "manifest.not-utf8"
    case manifestByteOrderMark = "manifest.bom"
    case manifestMissingFrontmatter = "manifest.missing-frontmatter"
    case manifestUnterminatedFrontmatter = "manifest.unterminated-frontmatter"
    case manifestYAMLError = "manifest.yaml-error"
    case manifestNotMapping = "manifest.not-mapping"
    case manifestMissingName = "manifest.missing-name"
    case manifestMissingDescription = "manifest.missing-description"
    case manifestInvalidName = "manifest.invalid-name"
    case manifestNameTooLong = "manifest.name-too-long"
    case manifestNameMismatch = "manifest.name-mismatch"
    case manifestDescriptionTooLong = "manifest.description-too-long"
    case manifestCompatibilityLength = "manifest.compatibility-length"
    case manifestInvalidFieldType = "manifest.invalid-field-type"
    case manifestUnknownField = "manifest.unknown-field"
    case manifestEmptyBody = "manifest.empty-body"
    case manifestLongBody = "manifest.long-body"
    case manifestMissingManifest = "manifest.missing"
    // References
    case missingReferencedFile = "references.missing-file"
    case referenceOutsidePackage = "references.outside-package"
    // Package contents
    case symlink = "package.symlink"
    case specialFile = "package.special-file"
    case hiddenFile = "package.hidden-file"
    case executableOutsideScripts = "package.executable-outside-scripts"
    case binaryExecutable = "package.binary-executable"
    case compiledArtifact = "package.compiled-artifact"
    case archive = "package.archive"
    // Scripts
    case remotePipeToShell = "scripts.remote-pipe-to-shell"
    case decodeAndExecute = "scripts.decode-and-execute"
    case destructiveDelete = "scripts.destructive-delete"
    case worldWritable = "scripts.world-writable"
    case persistence = "scripts.persistence"
    case credentialAccess = "scripts.credential-access"
    case credentialExfiltration = "scripts.credential-exfiltration"
    case exfiltrationEndpoint = "scripts.exfiltration-endpoint"
    case obfuscatedBlob = "scripts.obfuscated-blob"
    case privilegeEscalation = "scripts.sudo"
    case gatekeeperBypass = "scripts.gatekeeper-bypass"
    // Prompt injection
    case ignoreInstructions = "prompt.ignore-instructions"
    case concealFromUser = "prompt.conceal-from-user"
    case systemPromptManipulation = "prompt.system-prompt"
    case hiddenComment = "prompt.hidden-comment"
    case bidiControl = "prompt.bidi-control"
    case invisibleTag = "prompt.unicode-tag"
    case zeroWidth = "prompt.zero-width"
    case disableSafety = "prompt.disable-safety"
    case secretExfiltration = "prompt.secret-exfiltration"
    case autoRun = "prompt.auto-run"
    // Permissions
    case unrestrictedShell = "permissions.unrestricted-shell"
    case interpreterShell = "permissions.interpreter-shell"
    case unrestrictedWrite = "permissions.unrestricted-write"
    case networkTools = "permissions.network"
    case modelOverride = "permissions.model-override"
    case frontmatterHooks = "permissions.hooks"
    // Size
    case largePackage = "size.large-package"
    case manyFiles = "size.many-files"
    case overLimit = "size.over-limit"
    case unscannedFiles = "size.unscanned-files"

    public var category: FindingCategory {
        let prefix = rawValue.prefix { $0 != "." }
        return switch prefix {
        case "manifest": .manifest
        case "references": .references
        case "package": .package
        case "scripts": .scripts
        case "prompt": .promptInjection
        case "permissions": .permissions
        default: .size
        }
    }
}

/// One thing a check found, with enough context to act on it.
///
/// Findings describe text patterns. They never claim a skill is safe or malicious.
public struct Finding: Identifiable, Hashable, Codable, Sendable {
    /// Stable across rescans of the same content: rule, file and line, plus an index when one line
    /// matches the same rule more than once.
    public let id: String
    public let rule: FindingRule
    public let severity: FindingSeverity
    public let title: String
    /// What Atlas saw and why it matters.
    public let explanation: String
    /// A concrete next step.
    public let suggestion: String
    /// Path relative to the package root, such as `scripts/install.sh`.
    public let file: String?
    /// 1-based line number, when the finding points at a line.
    public let line: Int?
    /// A short, sanitised excerpt. Invisible and control characters are spelled out as `⟨U+XXXX⟩`.
    /// This is untrusted text from the skill: display it, never act on it.
    public let evidence: String?
    /// Certificate identity reported by the static signature check.
    public let signer: String?

    public var category: FindingCategory { rule.category }

    init(
        _ rule: FindingRule, _ severity: FindingSeverity, title: String, explanation: String, suggestion: String,
        file: String? = nil, line: Int? = nil, evidence: String? = nil, signer: String? = nil, index: Int = 0
    ) {
        self.rule = rule
        self.severity = severity
        self.title = title
        self.explanation = explanation
        self.suggestion = suggestion
        self.file = file
        self.line = line
        self.evidence = evidence.map(Evidence.sanitize)
        self.signer = signer
        var id = "\(rule.rawValue)@\(file ?? "-")"
        if let line { id += ":\(line)" }
        if index > 0 { id += "#\(index)" }
        self.id = id
    }

    /// Orders by severity (most severe first), then file and line.
    static func ordered(_ first: Finding, _ second: Finding) -> Bool {
        if first.severity != second.severity { return first.severity > second.severity }
        if first.file != second.file { return (first.file ?? "") < (second.file ?? "") }
        if first.line != second.line { return (first.line ?? 0) < (second.line ?? 0) }
        return first.id < second.id
    }
}

extension [Finding] {
    /// Gives findings that would share an ID a distinct, deterministic suffix, then sorts them.
    func normalized() -> [Finding] {
        var counts: [String: Int] = [:]
        let unique = map { finding -> Finding in
            let index = counts[finding.id, default: 0]
            counts[finding.id] = index + 1
            guard index > 0 else { return finding }
            return Finding(finding.rule, finding.severity, title: finding.title, explanation: finding.explanation,
                           suggestion: finding.suggestion, file: finding.file, line: finding.line,
                           evidence: finding.evidence, signer: finding.signer, index: index)
        }
        return unique.sorted(by: Finding.ordered)
    }

    public var highestSeverity: FindingSeverity? { map(\.severity).max() }
}

enum Evidence {
    static let limit = 120

    /// Makes untrusted text safe to display: spells out invisible characters, collapses whitespace
    /// and truncates.
    static func sanitize(_ text: String) -> String {
        var output = ""
        var count = 0
        for scalar in text.unicodeScalars {
            guard count < limit else { output += "…"; break }
            if scalar == "\t" || scalar == "\n" || scalar == "\r" {
                output += " "
            } else if Self.isInvisible(scalar) || scalar.properties.generalCategory == .control {
                output += String(format: "⟨U+%04X⟩", scalar.value)
            } else {
                output.unicodeScalars.append(scalar)
            }
            count += 1
        }
        return output.trimmingCharacters(in: .whitespaces)
    }

    static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        InvisibleCharacters.kind(of: scalar) != nil
    }
}

/// Characters that change how text reads without being visible.
enum InvisibleCharacters {
    enum Kind { case bidi, tag, zeroWidth }

    static func kind(of scalar: Unicode.Scalar) -> Kind? {
        switch scalar.value {
        case 0x202A...0x202E, 0x2066...0x2069: .bidi
        case 0xE0000...0xE007F: .tag
        case 0x200B...0x200F, 0x2060...0x2064, 0xFEFF, 0x180E, 0x061C: .zeroWidth
        default: nil
        }
    }
}
