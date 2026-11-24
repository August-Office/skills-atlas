# Architecture

Skills Atlas is a Swift package with two targets:

- **AtlasCore**: a library with no UI. It does discovery, identity, package inspection, installation, removal, iCloud sync, activity reading and file watching. Every filesystem operation runs inside the `Library` actor, off the main thread.
- **SkillsAtlas**: the SwiftUI app. `LibraryModel` (`@MainActor`, `@Observable`) owns app state and calls into `Library`.

Dependencies: [Yams](https://github.com/jpsim/Yams) for YAML frontmatter, plus Apple frameworks (CryptoKit, CoreServices/FSEvents, Charts).

## Core modules

| File | Responsibility |
|---|---|
| `Discovery.swift` | Where each agent looks for skills: skill roots, install folders, which agents read which folder, Claude plugin registry and `enabledPlugins`, Skills CLI lock files, watch targets. |
| `Library.swift` | The `Library` actor: scans, install, remove (to Trash), install history (`catalog.json`). |
| `Skill.swift` | Model types: `Agent`, `SkillManifest`, `SkillLocation`, `Skill`, `SkillAvailability`, `ScanIssue`. |
| `SkillIdentity.swift` | Groups copies into skills (`SkillGrouping`) and normalises sources (`Provenance`). |
| `PackageInventory.swift` | Walks a package once for preview, fingerprinting and install. `FingerprintCache` reuses content hashes while file metadata is unchanged. |
| `FileWatcher.swift` | FSEvents stream with an `EventFilter` that reports only relevant changes. |
| `Activity.swift` | Reads local Claude Code and Gemini CLI transcripts for skill calls. |
| `SkillsDirectory.swift` | skills.sh search and download. |
| `CloudSkill.swift` | iCloud Drive sync bundles. |
| `Health/ManifestValidator.swift` | Checks SKILL.md against the Agent Skills specification and finds missing referenced files. |
| `Health/SecurityScanner.swift` | Static checks for package contents, script patterns, prompt injection, invisible characters, requested permissions and size. |
| `Health/PackageContents.swift` | Bounded, read-only text access to a package, with Markdown code/prose splitting. |
| `Health/SecurityReview.swift` | `SecurityReview`, the per-package analysis, and `Library.securityReview(folder:)`. |
| `Health/HealthReport.swift` | `HealthReport` for the whole catalog, the fingerprint-keyed cache, and `Library.health(for:context:)`. |
| `Health/Finding.swift` | `Finding`, `FindingRule`, severities and evidence sanitising. |

## Skill identity

A name is not an identity, because two authors can publish skills with the same name. Copies with the same name belong to one skill when any of these hold:

1. their package fingerprints match (identical content),
2. they resolve to the same folder (a link and its target),
3. they come from the same known source: `github.com/owner/repo` from an Atlas receipt or a Skills CLI lock file, or `plugin:name@marketplace`.

Copies with no known source join the name's only attributed group. When two or more distinct sources share a name, the groups stay separate. Their IDs become `name@source`, and an unattributed copy that matches neither gets `name@local-<fingerprint prefix>`.

Plugin-cache copies never decide identity. A cache copy joins an active skill only when its content or source matches. The rest of a name's cache copies form a single cache-only entry, which the library keeps out of version comparisons.

## Package fingerprints

`sha256:` over a canonical listing of every entry in path order. Each line has:

- the entry kind,
- its NFC-normalised path,
- for files: the execute bit and a SHA-256 of the contents,
- for links: the link target.

Timestamps and owners are not included. `.git`, `.DS_Store` and `__MACOSX` are excluded everywhere: from preview, fingerprint and install. Other hidden files are included and flagged.

The fingerprint answers three questions:

- Are two copies identical?
- Has an installed copy changed since Atlas installed it? (`installedFingerprint` vs `fingerprint`)
- Did a reviewed folder change before install? (`reviewedFingerprint`)

Limits are 10,000 entries and 128 MB. Past either limit the fingerprint is `nil`, a `ScanIssue` explains why, and Atlas refuses to install the package.

## Installation

1. The person reviews a `PackageInventory`. It lists every file, including hidden and executable files, links, and anything excluded.
2. Atlas copies the source into a hidden staging folder next to the destination and removes the excluded names.
3. It rejects links and special files, then fingerprints the staged copy. If the fingerprint differs from the reviewed one, it refuses.
4. It records a receipt (date, source, fingerprint), then publishes the staged folder with `renamex_np(RENAME_EXCL)`. The rename is atomic and never replaces an existing folder. If the rename fails, Atlas rolls the receipt back.

`installTargets(for:project:)` picks the fewest install folders that cover a set of agents. It also reports any unrequested agents that read the same folder.

## Availability

Atlas reports only what it can check:

- `available`: in a folder the agent scans.
- `enabled` / `disabled`: a Claude plugin listed in `enabledPlugins`.
- `cached`: a plugin cache entry.
- `unknown`: anything else.

Observed use comes from activity reports and is never inferred from presence.

## File watching

After each scan, `LibraryModel` watches the skills roots, discovery's settings, plugin and lock files, and the real folders behind linked skills. The stream uses file-level FSEvents coalesced at 0.75 s. `EventFilter` drops unrelated changes such as transcripts under `~/.claude`.

Missing roots are watched through their nearest existing ancestor below the home folder. The home folder itself is never watched. Paths are canonicalised with `realpath` because FSEvents reports `/private/var` where Foundation's `resolvingSymlinksInPath` returns `/var`.

## Health and security

Analysis is static and read-only: it never runs scripts or acts on instructions in skill files. See [SECURITY.md](SECURITY.md) for the rules and their limits.

- `PackageAnalysis` reads one package: the inventory, then text files up to 1 MB each and 24 MB in total. It runs the manifest, permission, package and text checks. Findings are sorted by severity. IDs (`rule@file:line`, plus `#n` for repeats) stay stable while the content does.
- `Library.securityReview(folder:)` returns a `SecurityReview` with the findings, the checks that ran, and notes on what was skipped. A clean review says "No issues found by these checks".
- `Library.health(for:context:)` is `nonisolated`, so it runs on the global executor rather than the main actor or the `Library` actor. It analyses distinct packages in a bounded task group, up to 8 at a time, and throws `CancellationError` when cancelled. Results are cached in `HealthCache`, keyed by package fingerprint plus folder name. The folder name is part of the key because the name-matches-folder rule depends on it. After each run, the cache drops entries for packages no longer in the library.
- `HealthReport.locationFindings` keeps per-copy findings, so the inspector's Security tab doesn't need a second review.

## Performance baseline

Measured on 2026-11-24 with `ATLAS_BENCHMARK=1 ./scripts/test.sh -c release --filter Benchmarks`, on a real library of 295 skills and 597 copies, including the Codex plugin cache:

| Scan | Time |
|---|---|
| Cold (empty fingerprint cache) | 0.80 s |
| Warm | 0.45 s |

Warm scans reuse cached content hashes, so the remaining 0.45 s is file walking, `SKILL.md` reads, YAML parsing and grouping. The split between them hasn't been profiled yet.
