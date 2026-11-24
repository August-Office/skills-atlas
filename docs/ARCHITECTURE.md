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
| `Activity.swift` | The per-agent `ActivityReport` the current screens use, built from the activity index. |
| `Activity/` | Activity intelligence: log readers per agent, the incremental `ActivityIndex`, `ActivitySummary` queries, `ActivityInsights`, and the `Library` activity API. See [Activity](#activity). |
| `SkillsDirectory.swift` | skills.sh search and download. |
| `CloudSkill.swift` | iCloud Drive sync bundles. |
| `Projects/ProjectStore.swift` | Saved projects (`projects.json`), availability of their folders, migration of the old single-project setting. |
| `Projects/ProjectScan.swift` | Monorepo scopes and `scan(projects:)`, which tags each copy with its project and scope. |
| `Projects/AvailabilityMatrix.swift` | Skill × agent × scope presence, fingerprints and differences. |
| `Projects/SkillPlacement.swift` | `copySkill`, `InstallPlan` and `execute`: every multi-install goes through the install pipeline with conflict detection and backups. |
| `Portability/` | `BackupStore`, collections, collection export/import, inventory and skill export, project lockfiles, library backups, and the `ditto`/`zipinfo` archive helpers. |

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

## Projects

Projects are saved in `<state>/projects.json` (`version`, `projects`, `legacyMigrated`). The core never reads `UserDefaults`; the app passes its old `projectFolder` value to `migrateLegacyProjectFolder(_:)` once.

A project folder may contain nested scopes: folders up to four levels down that have their own agent skill folders, such as `packages/web/.claude/skills`. The walk skips hidden folders, links, skill packages, and dependency or build folders (`node_modules`, `build`, `dist`, `target`, `Pods`, …).

`scan(projects:)` scans the personal library once and each scope of each available project with `scan(project:)`, de-duplicates copies by path, and regroups them. The only change to the model is `SkillLocation.projectID` (a `UUID?`, nil for personal copies and single-project scans); the finer scope (`LibraryScope.project(id, subpath:)`) lives in `ProjectCatalog`.

## Plans, copies and backups

Collections, collection imports and restores produce an `InstallPlan`. Each item names the source folder and fingerprint (previewable with `inventory(folder:)`), the agent, the destination, and one action:

- `install`: nothing at the destination.
- `alreadyPresent`: an identical copy is there. Skipped.
- `conflict`: a different copy is there. `existingIsModified` says whether it changed since Atlas installed it. Replaced only when the person passes the item's id in `replacing`.
- `unavailable`: with the reason.

Planning writes nothing. `execute` installs each item through the normal pipeline (stage, validate, fingerprint check, receipt, `RENAME_EXCL`). To replace, Atlas checks the existing copy still has the fingerprint from the plan, copies it into `<state>/backups/<timestamp> <name> <id>/` with a `backup.json`, moves it aside, installs, and puts it back if the install fails.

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

A bare `.atlascollection` has no `package` fields; import resolves items to copies on the Mac by fingerprint, then source. The zip holds one folder with `collection.atlascollection` and `packages/<nn>-<name>/`. Import rejects archive entries with absolute paths, `..` or links, archives over 512 MB (1 GB expanded), package paths outside `packages/`, and any package whose fingerprint or `SKILL.md` name differs from the manifest. Local folder paths are never exported.

### Library backup (`Skills Atlas Backup <date>.zip`)

One folder with `manifest.json` (`format: "skills-atlas.backup"`, `version`, `createdAt`, `entries`, `skipped`) and `packages/<nnn>-<name>/`. Each entry records the original path, agent and project (so the restore goes back through the install pipeline), the receipt's source and fingerprint, the backed-up fingerprint and whether the copy had local edits. Only copies with an Atlas install receipt whose folder identity still matches are included.

### Inventory export

`<name>.json` (`format: "skills-atlas.inventory"`) and `<name>.md`: agents, projects with their scopes, and every skill with its copies (path, scope, project, agents, version, fingerprints, local edits, link, source). Never file contents.

## Distribution

The app is packaged by shell scripts, so it builds the same way with Xcode or the Command Line Tools.

- **Version.** `VERSION` holds the marketing version (`CFBundleShortVersionString`). The build number
  (`CFBundleVersion`) is the git commit count, which Sparkle uses to order updates.
- **`scripts/build-app.sh`.** Builds each architecture with `swift build --arch`, joins them with
  `lipo`, and assembles `Skills Atlas.app`: Info.plist (bundle ID `io.github.teodorik.SkillsAtlas`,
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
  `appcast.xml` on the latest GitHub release.
- **CI.** `ci.yml` tests, checks `docs/AGENTS.md` against the registry, builds the universal app and a
  DMG. `release.yml` runs on `v*` tags: it builds and signs with secrets in a job that can only read
  the repository, then a separate job with `contents: write` and no secrets creates the draft release.
  See [RELEASING.md](RELEASING.md).
