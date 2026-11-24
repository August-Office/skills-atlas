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
| `Remote/` | `SkillSource` and its sources (skills.sh, GitHub, git, ZIP, local folder), `GitHubClient` (ETag cache, quota), Keychain token, `StagedPackage`, `RemoteSkill`, Skills CLI lock files, git hashes. |
| `Versions/` | Line diff (`TextDiff`), package comparison, install receipts, backups, update checks, transactional replace and rollback. |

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

## Performance baseline

Measured on 2026-11-24 with `ATLAS_BENCHMARK=1 ./scripts/test.sh -c release --filter Benchmarks`, on a real library of 295 skills and 597 copies, including the Codex plugin cache:

| Scan | Time |
|---|---|
| Cold (empty fingerprint cache) | 0.80 s |
| Warm | 0.45 s |

Warm scans reuse cached content hashes, so the remaining 0.45 s is file walking, `SKILL.md` reads, YAML parsing and grouping. The split between them hasn't been profiled yet.

## Remote sources

Network access only happens when the person asks: search, preview, list a repository, check for updates. Nothing runs in the background. Every source implements `SkillSource` (`list()` then `stage(_:)`) and ends in the same place: a `StagedPackage` in a private temporary folder (mode 0700), validated exactly like a local folder. The review UI reads its `PackageInventory`; `Library.install(_:agent:project:)` copies it with the reviewed fingerprint and records provenance. Nothing downloaded is ever executed.

| Source | How | Endpoints |
|---|---|---|
| skills.sh | Existing `SkillsDirectory` | `GET /api/search`, `GET /api/download/<owner>/<repo>/<skill>`. **Undocumented**: used by the `skills` CLI, unauthenticated, may change without notice. The documented `/api/v1` needs a Vercel token. |
| GitHub | `GitHubSource` + `GitHubClient` | `GET /repos/{o}/{r}/git/trees/{ref}?recursive=1` (one call lists a repo), `GET /repos/{o}/{r}/commits?sha=&path=&per_page=1` (commit SHA and last-updated date, at staging only), `raw.githubusercontent.com/{o}/{r}/{commit}/{path}` for files. All documented. Raw downloads aren't counted against the REST quota, but GitHub applies unpublished limits to anonymous downloads. |
| Git URL | `GitSource`, system `/usr/bin/git` | `clone --depth 1 --no-checkout --single-branch`, then `ls-tree` and `cat-file --batch`. No working tree is ever created. |
| ZIP | `ZipSource`, own central-directory reader | No child process. |
| Local folder | `LocalFolderSource` | Copy into staging. |

Accepted GitHub forms: `owner/repo`, `github.com/owner/repo`, `https://github.com/owner/repo(.git)`, `/tree/<ref>/<path>`, `/blob/<ref>/<path>/SKILL.md`. The first segment after `tree`/`blob` is the ref, so branch names containing `/` are ambiguous.

**GitHub quota.** `GitHubClient` sends `If-None-Match` with cached ETags (in memory, and on disk when given a cache folder), skips identical requests for `freshness` seconds (GitHub only exempts 304s from the quota for authenticated requests), records `x-ratelimit-*` in `rateLimit`, and throws `GitHubRateLimitError` with remaining quota and reset time. Batch update checks stop at the first rate-limit error. An optional token lives in the login Keychain (`KeychainGitHubToken`), is only sent to api.github.com, and is stripped on cross-host redirects; it's never written to files or messages.

**Integrity.** Every file downloaded from GitHub is checked against its git blob SHA from the tree, so a moved branch or a tampered response can't slip in. Links (mode 120000) and submodules are refused with the path named.

**Git hardening.** `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `credential.helper=`, system and global config ignored, `protocol.allow=never` except https/ssh/git/file (never `ext::`), `GIT_TERMINAL_PROMPT=0`, `ssh -o BatchMode=yes`, LFS smudge off, a 120 s deadline and an output cap. URLs starting with `-` or containing `::` are rejected, and credentials are removed from URLs before they're stored. `isGitAvailable` checks `xcode-select -p` first so `/usr/bin/git` never triggers the Command Line Tools install prompt.

**ZIP safety.** `ditto -x -k` would recreate links and only reveal sizes after writing, so Atlas reads the central directory itself and rejects the archive before writing anything: encrypted entries, methods other than stored/deflate, ZIP64, absolute paths, `..`, backslashes, links and special files (Unix mode bits), duplicate or case-colliding names, a path that is both a file and a folder, more than 10,000 entries or 128 MB declared. Deflate runs through the Compression framework with a hard cap at each entry's declared size (stopping lying "zip bombs" mid-stream), then CRC-32 is checked. `__MACOSX/` and `.DS_Store` are skipped.

## Provenance and receipts

`Library.Installation` (in `catalog.json`) gained optional `provenance` (`ProvenanceRecord`: source kind, repository, path in repo, ref, commit, tree SHA, version, content hash), `updated` and `restoredFrom`. All new fields are optional, so catalogs written by earlier versions decode unchanged (tested). `Library.receipt(for:)` exposes the receipt.

Skills installed by the `skills` CLI are read from `~/.agents/.skill-lock.json` (version 3; older versions are discarded, as the CLI does) and `<project>/skills-lock.json` (versions 1–2) by `Library.skillsCLIEntries(project:)`. `skillsCLIHasLocalModifications` compares the folder offline against `skillFolderHash` (git tree SHA, computed locally by `GitHash.tree`) or `computedHash` (a port of the CLI's `hashSkillFiles`). The port follows the CLI source and is tested for its rules, but hasn't been compared with a hash the real CLI wrote.

## Updates, backups and rollback

1. `Library.updateCandidates(in:project:)` finds copies with a GitHub receipt, a legacy skills.sh/GitHub origin, or a CLI lock entry.
2. `UpdateChecker.check` makes one trees call per repository and ref and compares the folder's tree SHA with the recorded one. Local modifications come from the receipt fingerprint, or the CLI tree hash; when neither exists the state is `unknown` and treated as modified.
3. `UpdateChecker.plan` stages the new version and diffs it against the current copy (`PackageDifference`, with Myers line diffs).
4. `Library.applyUpdate(_:decision:)` refuses `.update` when the copy has (or may have) local changes; `.overwriteLocalChanges` and `.keepBoth` (a pinned, never-pruned backup of the edits) are explicit. It re-checks the local fingerprint, backs up, stages next to the target, checks the staged fingerprint, writes the receipt, swaps with `renamex_np(RENAME_SWAP)`, then verifies the swapped-out folder is the one it backed up and swaps back if not. Links are never replaced.

Backups live in `stateDirectory/backups/<skill>/<epoch-ms>-<fingerprint prefix>/` with `package/` and `manifest.json`. `BackupPolicy` keeps 5 unpinned versions per skill and 200 MB in total, pruning oldest first and never the backup just taken. `rollback(location:to:)` backs up the current copy first (so a rollback can be undone), restores through the same swap, and records `restoredFrom`. `compare` works between any two folders, a copy and a staged version, or a copy and a backup.
