# Architecture

SwiftPM builds two executables. The SwiftUI app and the command-line tool share AtlasCore.

- **AtlasCore** owns discovery, identity, comparisons, placement, sync, activity and Health. The `Library` actor coordinates scans and writes. Independent operations such as Health analysis also run outside the actor.
- **AtlasCoordination** owns refresh generations, watcher lifetimes, iCloud scheduling and serialization of sync actions. This target has no SwiftUI dependency.
- **SkillsAtlas** presents the macOS app. Its main-actor `LibraryModel` owns selection, sheets and published results.
- **AtlasCLI** implements commands, reports and the MCP server. The **atlas** executable supplies the entry point.

[Package.swift](../Package.swift) declares dependencies and vendored targets. The [architecture audit](AUDIT.md) describes the design priorities and remaining risks.

## Core modules

| File | Responsibility |
|---|---|
| `Discovery.swift` | Where each agent looks for skills: skill roots, install folders, which agents read which folder, Claude plugin registry and `enabledPlugins`, Skills CLI lock files, watch targets. |
| `Library.swift` | The `Library` actor: scans, install, remove (to Trash), install history (`catalog.json`). |
| `Skill.swift` | Model types: `Agent`, `SkillManifest`, `SkillLocation`, `Skill`, `SkillAvailability`, `ScanIssue`. |
| `SkillIdentity.swift` | Groups copies into skills (`SkillGrouping`) and normalises sources (`Provenance`). |
| `PackageInventory.swift` | Walks a package once for preview, fingerprinting and install. `FingerprintCache` reuses content hashes while file metadata is unchanged. |
| `FileWatcher.swift` | FSEvents stream with an `EventFilter` that reports only relevant changes. |
| `Activity.swift` | The per-agent `ActivityReport` the current screens use, built from the activity index. |
| `Activity/` | Activity intelligence: log readers per agent, the incremental `ActivityIndex`, `ActivitySummary` queries, `ActivityInsights`, and the `Library` activity API. See [Activity](#activity). |
| `SkillsDirectory.swift` | skills.sh search and download. |
| `CloudSkill.swift` | iCloud Drive sync bundles. |
| `Projects/ProjectStore.swift` | Saved projects (`projects.json`), availability of their folders, migration of the old single-project setting. |
| `Projects/ProjectScan.swift` | Monorepo scopes and `scan(projects:)`, which tags each copy with its project and scope. |
| `Projects/AvailabilityMatrix.swift` | Skill × agent × scope presence, fingerprints and differences. |
| `Projects/SkillPlacement.swift` | `copySkill`, `InstallPlan` and `execute`: every multi-install goes through the install pipeline with conflict detection and backups. |
| `Portability/` | `BackupStore`, collections, collection export/import, inventory and skill export, project lockfiles, library backups, and the archive helpers (`ditto` to create, Atlas's own ZIP reader to extract). |

| `Health/ManifestValidator.swift` | Checks SKILL.md against the Agent Skills specification and finds missing referenced files. |
| `Health/SecurityScanner.swift` | Static checks for package contents, script patterns, prompt injection, invisible characters, requested permissions and size. |
| `Health/PackageContents.swift` | Bounded, read-only text access to a package, with Markdown code/prose splitting. |
| `Health/SecurityReview.swift` | `SecurityReview`, the per-package analysis, and `Library.securityReview(folder:)`. |
| `Health/HealthReport.swift` | `HealthReport` for the whole catalog, the fingerprint-keyed cache, and `Library.health(for:context:)`. |
| `Health/Finding.swift` | `Finding`, `FindingRule`, severities and evidence sanitising. |

| `Remote/` | `SkillSource` and its sources (skills.sh, GitHub, git, website discovery index, ZIP, local folder), the strict ZIP and tar.gz readers (`PackageArchive`), `GitHubClient` (ETag cache, quota), Keychain token, `StagedPackage`, `RemoteSkill`, Skills CLI lock files, git hashes. |
| `Versions/` | Line diff (`TextDiff`), package comparison, install receipts, backups, update checks, transactional replace and rollback. |

## Skill identity

A name is not an identity, because two authors can publish skills with the same name. Copies with the same name belong to one skill when any of these hold:

1. their package fingerprints match (identical content),
2. they resolve to the same folder (a link and its target),
3. they come from the same known source: `github.com/owner/repo` from an Atlas receipt, a Skills CLI lock file or GitHub CLI's `github-repo` metadata, or `plugin:name@marketplace`. A GitHub CLI copy from another host (`*.ghe.com`) keeps its host in the key, so it stays a different source.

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
3. It rejects links and special files, resets permissions (folders 0755, files 0644, or 0755 when executable, so no setuid, setgid, sticky or group/other write bits survive), then fingerprints the staged copy. If the fingerprint differs from the reviewed one, it refuses.
4. It records the pending install, publishes the staged folder with `renamex_np(RENAME_EXCL)`, then commits its receipt. The rename is atomic and refuses to replace an existing folder.

`installTargets(for:project:)` picks the fewest install folders that cover a set of agents. It also reports any unrequested agents that read the same folder.

## Installed by

`SkillInstaller` answers who put a copy on this Mac: an agent (`.agent(Agent)`, for what the agent itself brings), Skills Atlas, the Skills CLI, GitHub CLI or iCloud. It is separate from who can read a copy (`SkillLocation.agents`) and from who published it (`provenance`).

A scan sets `SkillLocation.attribution` from records only, using the same `installationDetails` code the review sheets use, so the two always agree:

- Built-in roots (Codex `.system`, Grok Build `skills-cursor`): the agent. Account-synced copies (`~/.claude/skills/synced`, one or two levels deep): the agent. Claude and Gemini plugins and the Codex plugin cache: the agent.
- Personal and project copies: an Atlas install or iCloud restore receipt, else an entry in the Skills CLI lock, else GitHub CLI's record in SKILL.md (below), else a receipt Atlas wrote when it updated the copy. A link takes the record of the real folder it points at, when that folder is in the scan.
- A personal copy with no record has no installer, whichever folder it sits in. Any tool can write to `~/.cursor/skills` or `~/.agents/skills`, so Atlas never guesses from the path.

`gh skill install` keeps no lock of its own for this. It re-serialises the frontmatter with `github-repo` (`https://<host>/<owner>/<repo>`), `github-repo-id`, `github-ref`, `github-tree-sha`, `github-path` and, with `--pin`, `github-pinned` in the `metadata` map; a local install gets `local-path`. A copy counts as GitHub CLI's when it has `github-repo` and a valid `github-tree-sha`, or `local-path` (`GitHubCLIRecord`). gh also writes every GitHub install into `~/.agents/.skill-lock.json`, so a lock entry with the same repository, folder and tree SHA as the copy's metadata is gh's, not the Skills CLI's. The Skills CLI never writes these keys, and a tree SHA can't name the folder that contains it, so the match can't come from a published SKILL.md that happens to carry gh's keys.

`Skill.installers` lists the installers of the active copies once each, agents first in registry order, then the Skills CLI, GitHub CLI, Atlas and iCloud. CLI and MCP output show them as `installedBy` (display name; a list per skill and one name per copy, omitted when unrecorded), and so does the inventory export. These are additive keys, so the inventory stays at `version: 1`.

Built-in and account-synced copies belong to their agent. They can't be removed, edited or synced, and `Skill.comparableLocations` leaves them out of version comparisons and Health duplicate checks, so a same-named personal copy doesn't raise a conflict against them.

## Availability

Atlas reports only what it can check:

- `available`: in a folder the agent scans.
- `enabled` / `disabled`: a Claude plugin listed in `enabledPlugins`.
- `cached`: a plugin cache entry.
- `unknown`: anything else.

Observed use comes from activity reports and is never inferred from presence.

### Asking an agent

`AgentLoadCheck.swift` asks an agent which skills it loaded, only from the inspector's button. `Library.askLoadedSkills` starts the agent in an empty private folder through `ProcessRunner.exchange`, which keeps its input open, reads lines until one answers, then stops it. Claude Code gets one `initialize` control request in stream-json mode and answers with its commands. It runs with `disableAllHooks`, `--strict-mcp-config`, `--setting-sources user` and `--no-session-persistence`; without the first, a person's SessionStart hooks run. Codex's `app-server` answers `skills/list`. Checked on 2026-12-02 with Claude Code 2.1.333 and Codex 0.172.0. Claude lists skills by the `name` in SKILL.md, adds the namespace when a built-in command has the same name, and leaves out `user-invocable: false` skills. Codex matches by resolved file path. An answer older than a copy's install, creation or edit isn't used. Project copies aren't checked: starting an agent inside a project would apply that project's settings.

`SkillManifest.invocation` reads `disable-model-invocation` and `user-invocable`. `ATLAS_ASK_AGENTS=1 ./scripts/test.sh --filter asksTheRealAgents` runs the check against the agents on this Mac.

## Activity

Atlas reads agent logs on this Mac to see which skills were used. Nothing leaves the Mac, and nothing is written to disk unless the person turns that on.

### Readers

Each agent's `ActivitySource` has a reader. All of them ignore unknown fields and line types, skip malformed lines (counted in `ActivityCoverage.malformedLines`), skip lines over 16 MiB, and skip files over 64 MiB (counted in `skippedTooLarge`). JSONL files are streamed in 1 MiB chunks. Formats are in [research/activity-and-discovery.md](research/activity-and-discovery.md).

| Source | Files | What counts | Format checked against |
|---|---|---|---|
| Claude Code | `$CLAUDE_CONFIG_DIR/projects/**/*.jsonl`, including `subagents/` | `Skill` tool_use paired with its tool_result (`is_error` or `toolUseResult.success == false` is a failure). Typed `/skill` counts only when the following `isMeta` "Base directory for this skill:" message confirms it, which also excludes built-in commands. The base directory gives the skill folder. | Real local transcripts |
| Codex | `$CODEX_HOME/sessions/**/rollout-*.jsonl` and `archived_sessions/` | Observed: the injected `<skill><name>…<path>…` user message from a `$skill` selection. Inferred: a shell or exec call that reads a `SKILL.md` with `cat`, `sed`, `head`, `tail`, `nl`, `less`, `more`, `bat` or `view`, once per skill per turn and not after a selection of the same skill. Model and cwd come from `turn_context` and `session_meta`. | Real local rollouts |
| Gemini CLI | `$GEMINI_CLI_HOME/.gemini/tmp/<slug>/chats/**` (`.jsonl`, legacy `.json`) | `activate_skill` calls with status `success`; `error` is a failure; others are ignored. `$patch`, `$rewindTo` and `$set` are applied. The slug maps to a folder through `projects.json`. | Gemini CLI source only |
| OpenCode | `$OPENCODE_DB`, else `$XDG_DATA_HOME/opencode/opencode*.db` (default `~/.local/share`) | v2 `session_part` tool parts named `skill` (input `id`) and v1 `part` rows with `tool: "skill"` (input `name`); `completed` is a success, `error` a failure. Opened with `SQLITE_OPEN_READONLY` and a 500 ms busy timeout; a locked database is reported as `busy` and retried next refresh. Missing tables are tolerated. | OpenCode source only |
| Copilot CLI | `$COPILOT_HOME/session-state/**/events.jsonl` | `skill.invoked` events. `user-invoked` → user, `agent-invoked` → model, `context-load` → automatic. | SDK schema only; folder layout unverified |
| Qwen Code | `~/.qwen/projects/**/chats/*.jsonl` | `skill` `functionCall` answered by a `functionResponse`; an `error` in the response is a failure. | Qwen Code source only |

### Events and evidence

Readers produce `ActivityEvent`s: agent, skill name, skill folder when the log names it, model, project (cwd), session, date, outcome, evidence and trigger. `evidence` is `.observed` for an explicit record and `.inferred` for Codex `SKILL.md` reads. Every event has an ID built from the log's own identifiers (tool-use ID, prompt ID, call ID, event ID), so repeated, resumed and forked transcripts are counted once.

### Index

`ActivityIndex` is an actor owned by `Library`. It keeps:

- **Buckets**: counts of successes and failures, with first and last use, per skill × folder × agent × model × project × day × evidence × trigger. No prompt text, message content or per-event records.
- **Seen IDs**: truncated SHA-256 digests of event IDs, for deduplication.
- **Cursors**: per file, size, modification date, inode and the offset read so far. Append-only logs (Claude, Codex, Copilot, Qwen) are read from the last offset, with the parser's small state (unanswered calls, current model and cwd) carried over. A line still being written is read next time. Gemini chats and OpenCode databases can change earlier content, so a changed file is re-read whole and its previous contribution is replaced.

Files that disappear keep their counts, because agents prune old transcripts. Counts persist to `activity.json` in the state directory only after `setActivityPersistence(true)`; the file's presence is the consent record, and turning persistence off deletes it. `clearActivity()` forgets everything.

### Queries and insights

`ActivitySnapshot.summary(for:)` matches buckets to library skills, most reliable first: the skill folder (`.path`), Claude's namespace-aware invocation name (`.invocationName`), then the manifest or folder name of a copy the agent reads (`.name`, or `.ambiguousName` when several skills share it). `ActivitySummary` answers most used (observed only unless asked), recently used, skills with no observed usage, failures, breakdowns by agent, model and project, usage per day, and per-skill details. A skill is listed as "no observed usage in available history" only when an agent that loads it had history to read.

`ActivityInsights.generate(skills:summary:)` returns structured insights: no observed usage, only inferred usage, failed activations, availability unconfirmed, local modifications, shared installation, and conflicting project versions.

## File watching

`RefreshCoordinator` coalesces overlapping requests. It publishes only when the generation and selection still match after the scan and agent lookup. Each watcher checks its generation before reloading and again before asking iCloud to sync. `SyncCoordinator` combines pending requests, queues manual changes and schedules checks every 15 seconds during transfers or every five minutes when idle.

After each scan, `LibraryModel` supplies the coordinator with the skill roots, discovery's settings, plugin and lock files, and the real folders behind linked skills. The stream uses file-level FSEvents coalesced at 0.75 s. `EventFilter` drops unrelated changes such as transcripts under `~/.claude`.

Missing roots are watched through their nearest existing ancestor below the home folder. The home folder itself is never watched. Paths are canonicalised with `realpath` because FSEvents reports `/private/var` where Foundation's `resolvingSymlinksInPath` returns `/var`.

## Health and security

Analysis is static and read-only: it never runs scripts or acts on instructions in skill files. See [SECURITY.md](SECURITY.md) for the rules and their limits.

- `PackageAnalysis` reads one package: the inventory, then text files up to 1 MB each and 24 MB in total. It runs the manifest, permission, package and text checks. Findings are sorted by severity. IDs (`rule@file:line`, plus `#n` for repeats) stay stable while the content does.
- `Library.securityReview(folder:)` returns a `SecurityReview` with the findings, the checks that ran, and notes on what was skipped. A clean review says "No issues found by these checks".
- `Library.health(for:context:)` is `nonisolated`, so it runs on the global executor rather than the main actor or the `Library` actor. It analyses distinct packages in a bounded task group, up to 8 at a time, and throws `CancellationError` when cancelled. Results are cached in `HealthCache`, keyed by package fingerprint plus folder name. The folder name is part of the key because the name-matches-folder rule depends on it. After each run, the cache drops entries for packages no longer in the library.
- `HealthReport.locationFindings` keeps per-copy findings, so the inspector's Security tab doesn't need a second review.

A `curl … | sh` that a script only prints to standard error, such as an install hint, is a note titled "Suggests an install command" instead of a critical finding (`SecurityScanner.isPrintedHint`). The rule is narrow: one literal string the shell can't expand, nothing else on the line, and nothing in the package that could run printed text or change what `echo` does. Anything else stays critical, and printed lines don't use up the per-file limit. `PrintedHintTests` holds the attempts to hide behind it.

`HealthReport.agentOwned` holds warnings and notes whose every copy is built-in or account-synced. They're left out of `items`, so out of the counts, `atlas health` and `--fail-on`; critical ones stay.

Before running a pattern on a line, `LinePrefilter` checks that the line has the words the pattern can't match without, letters compared without case. It may only skip lines that can't match, so a line holding a character that folds to ASCII letters (`ſ`, `K`, ligatures) is never skipped. When you add or change a pattern, list words that every one of its alternatives needs. `LinePrefilterTests` compares results with and without it for every pattern, and `ATLAS_PREFILTER=1 ./scripts/test.sh -c release --filter realLibrary` does so for every skill on the Mac.

## Performance baseline

On 2026-12-02 (169 skills, Apple silicon, release builds, medians): `atlas health` 574 ms, 1,852 ms in 0.1.1 with 131 skills found; `atlas list` 219 ms, 207 ms in 0.1.1. The app's processor time in the 14 s after opening: 2.9 s, 9.0 s in 0.1.1. Footprint 108 MB, 110 MB in 0.1.1.

Measured on 2026-11-24 with `ATLAS_BENCHMARK=1 ./scripts/test.sh -c release --filter Benchmarks`, on a real library of 295 skills and 597 copies, including the Codex plugin cache:

| Scan | Time |
|---|---|
| Cold (empty fingerprint cache) | 0.80 s |
| Warm | 0.45 s |

Warm scans reuse cached content hashes, so the remaining 0.45 s is file walking, `SKILL.md` reads, YAML parsing and grouping. The split between them hasn't been profiled yet.

## Projects

Projects are saved in `<state>/projects.json` (`version`, `projects`, `legacyMigrated`). The core never reads `UserDefaults`; the app passes its old `projectFolder` value to `migrateLegacyProjectFolder(_:)` once.

A project folder may contain nested scopes: folders up to four levels down that have their own agent skill folders, such as `packages/web/.claude/skills`. The walk skips hidden folders, links, skill packages, and dependency or build folders (`node_modules`, `build`, `dist`, `target`, `Pods`, …).

`scan(projects:)` plans the personal and project scopes, then uses `scanBatch` to read history and global installation records once. It deduplicates paths, walks each physical package once, applies scope-local attribution and groups the combined locations once. Project copies carry `SkillLocation.projectID` and `ProjectCatalog` maps each path to its scope.

Each project walk admits up to 20,000 folders. Reaching the limit with additional eligible folders or failing to read a directory produces a scan issue. The matrix reports partial results. Inventory JSON includes `scanWarnings` when needed. Lockfile generation and verification fail on scan issues. Before publishing, Atlas regenerates the proposed lockfile and rereads the existing one. If either differs from the reviewed values, the user must review again.

A separately saved project owns its subtree, independent of sidebar order. The matrix counts each resolved package folder once when deciding which version is most common. Selecting an agent recomputes the comparison using only that agent’s cells. When several versions tie for first place, the matrix marks all verified versions involved.

`PackageComparisonSummary` tracks verified package fingerprints and unchecked copies independently. Two known fingerprints establish a difference even if another copy is unreadable. Tidy Up requires a complete comparison and exactly one verified fingerprint.

## Plans, copies and backups

Collections, collection imports and restores produce an `InstallPlan`. Each item names the source folder and fingerprint (previewable with `inventory(folder:)`), the agent, the destination, and one action:

- `install`: nothing at the destination.
- `alreadyPresent`: an identical copy is there. Skipped.
- `conflict`: a different copy is there. `existingIsModified` says whether it changed since Atlas installed it. Replaced only when the person passes the item's id in `replacing`.
- `unavailable`: with the reason.

Planning writes nothing. New installs use `RENAME_EXCL`. Both direct copies and plans check the reviewed destination and source digest before writing. A replacement also requires the destination folder identity and digest from review. Keep One Copy rechecks every physical folder and its full inventory before cleanup. Atlas refuses to replace folders containing Git metadata, links or special files that a backup cannot restore.

### Recovering an interrupted install or replacement

`PackageTransaction.swift` holds an advisory lock on the state directory during publication and recovery. Each history snapshot carries an in-memory SHA-256 digest of the bytes it read. Under the lock, writers check that digest against the current catalog before saving. A second read cannot make an older snapshot current. An atomic write to `catalog.json` keeps existing receipts and adds `pendingPackage` with the target, staging path, old identity and digest, and proposed receipt. The transaction renames the staged folder into place, verifies the displaced package on replacement, and commits the new receipt and linked receipts together while clearing the pending record. A failed verification triggers a swap back.

The next history load checks the identities and digests on disk. A completed rename advances the receipt. An untouched target retains its previous receipt. Unexpected contents leave the journal and folders in place and surface a history issue. CLI and MCP sessions operate on copies of history with recovery disabled. The [audit](AUDIT.md) lists interruption coverage and limits.

## File formats

All JSON is UTF-8, pretty-printed with sorted keys, dates in ISO 8601. Each file carries a format name and version; Atlas refuses versions it doesn't know.

### `skills-atlas.lock.json` (in a project folder)

```json
{
  "generator" : "Skills Atlas",
  "lockfileVersion" : 1,
  "skills" : [
    {
      "agents" : ["claude", "cursor", "copilot"],
      "fingerprint" : "sha256:…",
      "name" : "review",
      "path" : ".claude/skills/review",
      "source" : "github.com/owner/repo",
      "version" : "1.2"
    }
  ]
}
```

`path` is relative to the project and must stay inside it. `source`, `fingerprint` and `version` may be null. There are no timestamps, so the file changes only when skills change. `verifyLockfile` reports each entry as `matches`, `missing`, `modified`, `unexpected` (present but not listed) or `unverified` (no fingerprint). Atlas writes this file only through `writeLockfile`.

The Skills CLI's `skills-lock.json` is read, never written. Its hashes are git tree hashes, which can't be compared with package fingerprints, so Atlas only checks that each listed skill exists in `.agents/skills`.

### `.atlascollection` and `.atlascollection.zip`

```json
{
  "exportedAt" : "2026-11-24T10:00:00Z",
  "format" : "skills-atlas.collection",
  "items" : [
    { "fingerprint" : "sha256:…", "name" : "review", "package" : "packages/01-review",
      "provenance" : "github.com/owner/repo", "version" : "1.2" }
  ],
  "name" : "Web starter",
  "summary" : "…",
  "version" : 1
}
```

A bare `.atlascollection` has no `package` fields; import resolves items to copies on the Mac by fingerprint, then source. The zip holds one folder with `collection.atlascollection` and `packages/<nn>-<name>/`. Collection and backup archives are extracted with the same strict reader as ZIP sources (see [ZIP safety](#remote-sources)), never `ditto -x`. Import rejects archive entries with absolute paths, `..` or links, archives over 512 MB (1 GB or 50,000 entries expanded), entries that inflate past their declared size, package paths outside `packages/`, and any package whose fingerprint or `SKILL.md` name differs from the manifest. Local folder paths are never exported.

### Library backup (`Skills Atlas Backup <date>.zip`)

One folder with `manifest.json` (`format: "skills-atlas.backup"`, `version`, `createdAt`, `entries`, `skipped`) and `packages/<nnn>-<name>/`. Each entry records the original path, agent and project (so the restore goes back through the install pipeline), the receipt's source and fingerprint, the backed-up fingerprint and whether the copy had local edits. Only copies with an Atlas install receipt whose folder identity still matches are included.

### Inventory export

`<name>.json` (`format: "skills-atlas.inventory"`) and `<name>.md`: agents, projects with their scopes, and every skill with its copies (path, scope, project, agents, version, fingerprints, local edits, link, source, installedBy). Skills carry an `installedBy` list too. Never file contents.

## Distribution

The app is packaged by shell scripts, so it builds the same way with Xcode or the Command Line Tools.

- **Version.** `VERSION` holds the marketing version (`CFBundleShortVersionString`). The build number
  (`CFBundleVersion`) is the git commit count, which Sparkle uses to order updates.
- **`scripts/build-app.sh`.** Builds each architecture with `swift build --arch`, joins them with
  `lipo`, and assembles `Skills Atlas.app`: Info.plist (bundle ID `com.augustoffice.SkillsAtlas`,
  developer-tools category, macOS 14 minimum), the icon rendered from `assets/icon.svg`, fonts, logos,
  licences, and `Sparkle.framework` in `Contents/Frameworks` (rpath `@executable_path/../Frameworks`).
  It signs ad hoc by default, or with a Developer ID, the hardened runtime and
  `packaging/SkillsAtlas.entitlements` when `DEVELOPER_ID_APPLICATION` is set, signing Sparkle's helpers
  inside out. It notarises and staples only when notary credentials are present. Shared helpers are in
  `scripts/lib/common.sh`.
- **`scripts/make-dmg.sh`.** Makes a compressed (LZFSE) DMG with an Applications link, and signs,
  notarises and staples it when credentials exist.
- **Updates.** Sparkle 2 is a dependency of the app target only; `AtlasCore` stays free of it.
  `AppUpdater` in `SkillsAtlasApp.swift` starts Sparkle only inside a bundle whose Info.plist has both
  `SUFeedURL` and `SUPublicEDKey`, so `swift run` and keyless builds never contact the network.
  `SUEnableAutomaticChecks` is left unset, so Sparkle asks before checking automatically. The feed is
  `appcast.xml` on the latest GitHub release. Builds with a key also set `SUVerifyUpdateBeforeExtraction`
  and `SURequireSignedFeed`, so Sparkle checks an update's EdDSA signature before extracting it and
  refuses an unsigned appcast; `generate_appcast` signs the feed because the app requires it.
- **CI.** `ci.yml` tests, checks `docs/AGENTS.md` against the registry, builds the universal app and a
  DMG. `release.yml` runs on `v*` tags: it builds and signs with secrets in a job that can only read
  the repository, then a separate job with `contents: write` and no secrets creates the draft release.
  See [RELEASING.md](RELEASING.md).

## Remote sources

Network access only happens when the person asks: search, preview, list a repository, check for updates. Nothing runs in the background. Every source implements `SkillSource` (`list()` then `stage(_:)`) and ends in the same place: a `StagedPackage` in a private temporary folder (mode 0700), validated exactly like a local folder. The review UI reads its `PackageInventory`; `Library.install(_:agent:project:)` copies it with the reviewed fingerprint and records provenance. Nothing downloaded is ever executed.

| Source | How | Endpoints |
|---|---|---|
| skills.sh | Existing `SkillsDirectory` | `GET /api/search`, `GET /api/download/<owner>/<repo>/<skill>`. **Undocumented**: used by the `skills` CLI, unauthenticated, may change without notice. The documented `/api/v1` needs a Vercel token. |
| GitHub | `GitHubSource` + `GitHubClient` | `GET /repos/{o}/{r}/git/trees/{ref}?recursive=1` (one call lists a repo), `GET /repos/{o}/{r}/commits?sha=&path=&per_page=1` (commit SHA and last-updated date, at staging only), `raw.githubusercontent.com/{o}/{r}/{commit}/{path}` for files. All documented. Raw downloads aren't counted against the REST quota, but GitHub applies unpublished limits to anonymous downloads. |
| Git URL | `GitSource`, system `/usr/bin/git` | `clone --depth 1 --no-checkout --single-branch`, then `ls-tree` and `cat-file --batch`. No working tree is ever created. |
| Website | `WellKnownSource` | `GET /.well-known/agent-skills/index.json` ([Agent Skills Discovery RFC v0.2.0](https://github.com/cloudflare/agent-skills-discovery-rfc)), falling back to the v0.1 `/.well-known/skills/index.json` on a 404. One request lists a site. Staging downloads one artifact: a SKILL.md, or a `.zip`/`.tar.gz` with SKILL.md at its root. |
| ZIP | `ZipSource`, own central-directory reader | No child process. |
| Local folder | `LocalFolderSource` | Copy into staging. |

Accepted GitHub forms: `owner/repo`, `github.com/owner/repo`, `https://github.com/owner/repo(.git)`, `/tree/<ref>/<path>`, `/blob/<ref>/<path>/SKILL.md`. The first segment after `tree`/`blob` is the ref, so branch names containing `/` are ambiguous.

**GitHub quota.** `GitHubClient` sends `If-None-Match` with cached ETags (in memory, and on disk when given a cache folder), skips identical requests for `freshness` seconds (GitHub only exempts 304s from the quota for authenticated requests), records `x-ratelimit-*` in `rateLimit`, and throws `GitHubRateLimitError` with remaining quota and reset time. Batch update checks stop at the first rate-limit error. An optional token lives in the login Keychain (`KeychainGitHubToken`), is only attached to HTTPS requests for api.github.com (checked per request, whatever the client's base URL), and is stripped on cross-host redirects; it's never written to files or messages.

**Integrity.** Every file downloaded from GitHub is checked against its git blob SHA from the tree, so a moved branch or a tampered response can't slip in. Links (mode 120000) and submodules are refused with the path named.

**Git hardening.** `core.hooksPath=/dev/null`, `core.fsmonitor=false`, `credential.helper=`, system and global config ignored, `protocol.allow=never` except https/ssh/git/file (never `ext::`), `GIT_TERMINAL_PROMPT=0`, `ssh -o BatchMode=yes`, LFS smudge off, a 120 s deadline and an output cap. URLs starting with `-` or containing `::` are rejected, and credentials are removed from URLs before they're stored. `isGitAvailable` checks `xcode-select -p` first so `/usr/bin/git` never triggers the Command Line Tools install prompt.

**Website integrity.** Every v0.2 artifact must match the `sha256:` digest in the index, or staging stops before anything is written; the archive format is read from its first bytes, not from `Content-Type`. Entries with an invalid name, an unknown `type`, no valid digest or a non-HTTPS URL are skipped and listed in a warning. An index with an unknown `$schema` is refused. v0.1 entries (no `$schema`, a `files` list and no `type`) have no digests, so the listing warns that nothing could be checked; an unversioned index with v0.2-shaped entries is still read as v0.2. Websites use a shared `URLSessionTransport` with `RedirectPolicy.anyHTTPS`: no credentials are ever sent, and the index can already name any host. Pasted links and Skills CLI command sources are routed by one parser, `SourceAddress` (GitHub, website or git). Receipts record the index URL with the skill name as fragment (`…/index.json#name`), and the site's host is the provenance key.

**ZIP safety.** `ditto -x -k` would recreate links and only reveal sizes after writing, so Atlas reads the central directory itself and rejects the archive before writing anything: encrypted entries, methods other than stored/deflate, ZIP64, absolute paths, `..`, backslashes, links and special files (Unix mode bits), duplicate or case-colliding names, a path that is both a file and a folder, more than 10,000 entries or 128 MB declared (collection and backup archives: 50,000 entries and 1 GB). Deflate runs through the Compression framework with a hard cap at each entry's declared size (stopping lying "zip bombs" mid-stream), then CRC-32 is checked. `__MACOSX/`, `.DS_Store` and AppleDouble `._` files are skipped. `.tar.gz` archives from websites go through `TarArchive` under the same path rules (`ArchivePath`): gzip is inflated in memory with a cap and its CRC and length checked, header checksums are verified, pax `path`/`size` and GNU long names are honoured, and links and special entries are refused.

## Provenance and receipts

`Library.Installation` (in `catalog.json`) gained optional `provenance` (`ProvenanceRecord`: source kind, repository, path in repo, ref, commit, tree SHA, version, content hash), `updated` and `restoredFrom`. All new fields are optional, so catalogs written by earlier versions decode unchanged (tested). `Library.receipt(for:)` exposes the receipt.

Skills installed by the `skills` CLI are read from `~/.agents/.skill-lock.json` (version 3; since skills 1.10.0 the CLI migrates versions 1 and 2 on read, and so does Atlas: those entries keep their source, path and dates and have no folder hash, so local edits are unknown) and `<project>/skills-lock.json` (versions 1–2) by `Library.skillsCLIEntries(project:)`. `skillsCLIHasLocalModifications` compares the folder offline against `skillFolderHash` (git tree SHA, computed locally by `GitHash.tree`) or `computedHash` (a port of the CLI's `hashSkillFiles`). The port follows the CLI source and matches a `computedHash` written by `skills@1.9.0` and again by `skills@1.10.1` (the algorithm didn't change between them) for a folder with CRLF text, a binary file, `metadata.json`, a script and non-ASCII text (pinned in `SkillsCLIHashTests`).

## Updates, backups and rollback

1. `Library.updateCandidates(in:project:)` finds copies with a GitHub receipt, a legacy skills.sh/GitHub origin, a CLI lock entry, or GitHub CLI metadata for a github.com repository.
2. `UpdateChecker.check` makes one trees call per repository and ref and compares the folder's tree SHA with the recorded one. Local modifications come from the receipt fingerprint, or the CLI tree hash; when neither exists the state is `unknown` and treated as modified.
3. `UpdateChecker.plan` stages the new version and diffs it against the current copy (`PackageDifference`, with Myers line diffs).
4. `Library.applyUpdate(_:decision:)` refuses `.update` when the copy has (or may have) local changes; `.overwriteLocalChanges` and `.keepBoth` (a pinned, never-pruned backup of the edits) are explicit. It re-checks the local fingerprint, backs up, stages next to the target, checks the staged fingerprint, journals the change, swaps with `renamex_np(RENAME_SWAP)`, then verifies the swapped-out folder is the one it backed up and swaps back if not. Links are never replaced. Last, it syncs the CLI lock (below).

Backups live in `stateDirectory/backups/<skill>/<epoch-ms>-<fingerprint prefix>/` with `package/` and `manifest.json`. `BackupPolicy` keeps 5 unpinned versions per skill and 200 MB in total, pruning oldest first and never the backup just taken. `rollback(location:to:)` backs up the current copy first (so a rollback can be undone), restores through the same swap, and records `restoredFrom`. `compare` works between any two folders, a copy and a staged version, or a copy and a backup.

### GitHub CLI copies

Checked the way `gh skill update` does it (cli/cli `pkg/cmd/skills/update`, read on 2026-12-05):

- A copy with `github-pinned` isn't checked. Its state is `pinned(ref)`, the Updates list shows "Pinned to <ref>", and Update All leaves it out.
- The rest follow the latest release, else the default branch, whatever `github-ref` says: `GET /repos/{o}/{r}` (ID and default branch), then `GET /repos/{o}/{r}/releases/latest` (a 404 means no release), once per repository. A recorded `github-repo-id` that no longer matches fails the check, so a reused owner/name isn't trusted. Then one trees call as usual, compared with `github-tree-sha`.
- Local edits: gh rewrites the frontmatter, so the copy never has the upstream bytes. Offline, Atlas removes gh's lines from the `metadata` block and compares the folder's tree SHA. That matches when only lines were added, as Atlas writes them. Otherwise, only when an update is available, it reads the installed tree (`git/trees/{github-tree-sha}`) and SKILL.md's blob: any other file that differs, or a different body, is `modified`; equal frontmatter values (gh's keys left out, timestamps compared as text) are `unmodified`; different values are `unknown`, since they can come from gh's YAML rewrite. gh writes every file 0644, so modes aren't compared.
- After an Atlas receipt for the same tree SHA exists (from an update), its fingerprint decides instead.
- `plan` writes gh's keys into the staged SKILL.md before the diff, so the review shows them: the new `github-tree-sha`, the ref it checked (`refs/tags/<tag>` or `refs/heads/<branch>`), and `github-repo`, `github-repo-id` and `github-path` as recorded. `github-owner`, `github-sha` and `github-pinned` are removed, as gh does when it rewrites. The edit is line by line inside the `metadata` block (`GitHubCLIFrontmatter`), so comments, quoting, key order and nested maps stay. A block Atlas can't edit that way (a flow map, an anchor, tabs, duplicate keys) is left as published, and the copy then reads as managed by Atlas. A copy in `~/.agents/skills` also gets gh's lock entry synced, as below.
- Copies on other hosts aren't checked: the GitHub client only talks to api.github.com.

### Keeping the Skills CLI lock in step

After an update or a rollback replaces a copy in `~/.agents/skills/<name>` or `<project>/.agents/skills/<name>`, `Library.syncCLILock` rewrites that skill's entry so `skills check` agrees with the files. It runs after the swap and never fails the update: `UpdateOutcome.lock` and `RollbackOutcome.lock` (from `rollbackReportingLock`) are a `SkillsCLILockSync` (`notTracked`, `updated`, or `skipped` with a reason), and the update and restore screens show the reason.

- Global lock (version 3): `skillFolderHash` becomes the new git tree SHA, `commit` the new commit (removed when GitHub didn't report one, as the CLI does), and `updatedAt` now, as `toISOString()` writes it. `installedAt` and everything else stay.
- Project lock (version 2): `computedHash` becomes the hash of the new files and `commit` as above. The file has no timestamps. A version 1 lock is left to the CLI, which migrates it.
- Only entries with `sourceType` `github` and the same `owner/repo` as the update are touched.
- `OrderedJSON` parses the lock and writes it back in the CLI's format. Since skills 1.10.0 that is `JSON.stringify(_, null, 2)` with keys sorted at every level and a final newline, for both locks (`OrderedJSON.sortedForLock`). Only the changed members get new values: unknown fields, other skills and every other value are kept, but the whole file is written sorted, as the CLI would on its next write. `JSONSerialization` can't do this because it loses key order and writes `"key" : value`.
- The write goes to a temporary file in the lock's folder, then a rename over the real file (a linked lock is written through its link; permissions are kept). If the file changes while Atlas works, it retries once and then gives up. Atlas holds the CLI's `<lock>.lock` guard file for both locks (the CLI takes it for the global lock since 1.10.0), with the same 5 second stale rule.
- A lock that is damaged, has duplicate keys, or has a version Atlas doesn't write is never changed. That includes version 1 and 2 global locks: the CLI migrates those itself the next time it writes the lock.
- Every backup saves the entry's old values (`lock` in `manifest.json`), so a rollback restores them, `updatedAt` included, and undoing a rollback does the same. Backups from before this change have no snapshot: the hash is worked out from the backup's files and the commit comes from its receipt, or is removed.

### Website skills

A copy installed from a website's discovery index has a digest to compare. `Library.wellKnownUpdateCandidates` finds them from two records: an Atlas receipt whose provenance is `well-known` (its `contentHash` is the index digest at install, its `source` the index link), and a Skills CLI lock entry with `sourceType` `well-known`, a `wellKnownDigest` and a site (`sourceBaseUrl` in the global lock, `sourceUrl` in the project lock). Entries without a digest or a site are skipped, as the CLI skips them. `WellKnownUpdateChecker` fetches each site's index once through `WellKnownSource.list()` (so the index size limit and transport timeouts apply), finds the entry by its upstream name (`skillName` after `--rename`, else the lock key) and compares digests. A site on the older v0.1 layout has no digests, so the result is a failure with that reason. Local edits come from the receipt fingerprint or the project lock's `computedHash`, and are unknown for the global lock. Nothing is downloaded or applied by the check.

## Welcome Tour and tips

`WelcomeTour.swift` holds whether the Welcome Tour is up and which of its five steps it is on. `WelcomeTourView.swift` and `WelcomeTourSteps.swift` draw it over the library, using `WelcomeLibrary`, a summary of the person's own skills and agents built once per scan. The show-once rule is `WelcomeTourRecord.opensAtLaunch` in AtlasCore. It opens the tour once for everyone, new or updating: whenever the saved record isn't `seen`. Finishing or skipping saves `seen`. Leaving it for a skill, through Quick Find, the menu bar or a notification, keeps `pending`, so it opens again at the next launch. Screenshot, fixture and performance runs never open the tour or save a record. While it is up, the library leaves the window and Sparkle doesn't start. Risky-skill notifications wait for it to close, and Health refreshes then.

`WhatsNew.swift` shows release notes in a sheet, parsed from the bundled `CHANGELOG.md` by `ReleaseNotes` in AtlasCore. `WhatsNewRecord.showsChangesSince` decides whether it opens at launch: only after an update, and never on a first launch or when the Welcome Tour opens. 0.2.0 saved no record, so a finished tour with no saved version counts as 0.2.0. `ReleaseHighlights.all` holds the agent names and logos shown above a version's notes. Sparkle starts when the sheet closes.

`InfoTip` (`InfoTip.swift`) moves background a person reads once behind an ⓘ: a tooltip on hover, a popover on click, and a VoiceOver hint. Its rule is that it never hides deletion, security or privacy consequences. Those stay on screen beside the control, where the person reads them before acting.

## Screenshot checks

`scripts/snapshots.sh` renders the app's screens and compares them with the PNGs in `Tests/Snapshots`. It builds the debug app and runs the debug snapshot modes (`ATLAS_SNAPSHOTS`, `ATLAS_SNAPSHOT_ONLY`; see `LibraryView+Snapshots.swift`) for home, quickfind, welcome, highlight, health, activity, iCloud, installers, use, narrow, sidebar and settings. Fixture runs render attached sheets and their parents separately through AppKit. Quick Find uses the same path so window-server blur does not affect the background comparison. The optional `matrix` mode opens a fixture cell for inspection. Pass `ATLAS_SNAPSHOT_PROJECT` to include a project. Native controls and window chrome can differ on the macOS 15 CI runner. Modes that draw both appearances run once. Narrow, sidebar and settings draw one, so they run twice with `ATLAS_SNAPSHOT_APPEARANCE=light` and `dark`. The animated modes (orb, breath) and the ones that need the network or a project folder (routes, command, portability, promo) are left out. Tour repeats other modes, so it is left out too.

Nothing reads the real home folder. `ATLAS_SNAPSHOT_FIXTURE` points at a copy of `Tests/Fixtures/SnapshotLibrary`, which holds a fake `home/` with a few skills for Claude Code and `.agents/skills`, plus a Claude transcript for the Activity screens. In that mode (debug builds only, see `FixtureMode.swift`):

- `Library` scans the fixture home and keeps its state in a scratch folder.
- `AtlasClock.now` is fixed at noon UTC on 15 June 2026, and the script sets `TZ=UTC`. Relative dates ("2 weeks ago") are measured from it.
- Every network request fails: the shared transport, Skills.sh and avatars all check `FixtureMode.requireNetwork()`.
- Animations are off. `atlasReduceMotion` reads as on, which keeps the orb at rest, and a root transaction disables SwiftUI animations.

The script copies the fixture to `/private/tmp/skills-atlas-fixture` and sets one modification time on it, because the inspector shows folder paths and file dates. The runner gives the fixture executable a temporary name and clears its preferences domain between launches. The regular debug app keeps its settings.

`scripts/snapshot-diff.swift` does the comparison. Baselines are stored at half of 1x so the set stays near 5 MB. A render is scaled to the same size, cut into 4 by 4 pixel blocks, and a block counts as changed when its mean colour difference is over 7%. A screen fails when more than 1% of its blocks changed, or its size differs by more than 2 pixels. Failures write `<name>-diff.png` (the render with changed blocks in red) under `.build/snapshots/diffs`. The comparison skips two Quick Find frames whose empty selection depends on the pointer position. The Skills.sh result uses a local fixture link.

```sh
./scripts/snapshots.sh                 # build, render, compare; non-zero on a regression
./scripts/snapshots.sh --record        # replace the baselines after an intended UI change
./scripts/snapshots.sh home health     # only some modes
```

Review the changed PNGs before committing a new set. Fonts and window chrome differ between macOS releases, so record on the release CI uses when you can. The CI job is report-only until the baselines match its runner; see the comment in `.github/workflows/ci.yml`.
