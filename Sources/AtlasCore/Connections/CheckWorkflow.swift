import Foundation

/// A GitHub Actions workflow that runs Skills Atlas Check (the repository's `action.yml`) on pull
/// requests that touch skills. The app offers to add it to a project; nothing runs locally.
public struct CheckWorkflow: Equatable, Sendable {
    public static let relativePath = ".github/workflows/skills-atlas-check.yml"
    public static let actionRepository = "August-Office/skills-atlas"

    /// The app's version. Without a commit, the workflow uses the tag `v` plus this version, which
    /// someone with push access could move; the text says so and asks the reader to pin a commit.
    public let version: String
    public let failOn: String
    /// The full commit SHA of the release, from the app's `AtlasReleaseCommit` Info.plist key. When
    /// set, the workflow pins it, so the code that runs can't change under the same reference.
    /// Anything that isn't 40 lowercase hex characters is ignored (nil), never written into YAML.
    public let commit: String?

    public init(version: String, failOn: String = "critical", commit: String? = nil) {
        self.version = version
        self.failOn = failOn
        self.commit = commit.flatMap(Self.validCommit)
    }

    /// `text` when it's a full 40-character lowercase hex commit SHA, else nil.
    public static func validCommit(_ text: String) -> String? {
        text.utf8.count == 40 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } ? text : nil
    }

    /// The `uses:` line, with a comment above it when only the tag is known.
    private var actionStep: String {
        if let commit {
            return "      - uses: \(Self.actionRepository)@\(commit) # v\(version)"
        }
        return """
                  # A tag can be moved. Replace v\(version) with the release's full commit SHA to pin it.
                  - uses: \(Self.actionRepository)@v\(version)
            """
    }

    public var text: String {
        """
        # Reviews agent skills on pull requests with Skills Atlas.
        # Findings appear as annotations on the diff.
        # https://github.com/\(Self.actionRepository)/blob/main/docs/CHECK.md
        name: Skills Atlas Check

        on:
          pull_request:
            paths:
              - "**/SKILL.md"
              - "**/skills/**"
          workflow_dispatch:

        permissions:
          contents: read

        jobs:
          check:
            runs-on: macos-15
            timeout-minutes: 20
            steps:
              - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
                with:
                  persist-credentials: false
        \(actionStep)
                with:
                  fail-on: \(failOn)

        """
    }

    /// Writes the workflow into `project`. Refuses to replace a file that's already there, or to
    /// write through a link.
    public func write(to project: URL) throws -> URL {
        let url = project.appending(path: Self.relativePath)
        let manager = FileManager.default
        if (try? manager.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw AtlasError("\(Self.relativePath) is a link. Atlas won’t write through it.")
        }
        if manager.fileExists(atPath: url.path) {
            throw AtlasError("\(Self.relativePath) already exists. Atlas won’t replace it.")
        }
        for folder in [".github", ".github/workflows"] {
            let path = project.appending(path: folder).path
            if (try? manager.destinationOfSymbolicLink(atPath: path)) != nil {
                throw AtlasError("\(folder) is a link. Atlas won’t write through it.")
            }
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }
}
