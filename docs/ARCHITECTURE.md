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

## Performance baseline

Measured on 2026-11-24 with `ATLAS_BENCHMARK=1 ./scripts/test.sh -c release --filter Benchmarks`, on a real library of 295 skills and 597 copies, including the Codex plugin cache:

| Scan | Time |
|---|---|
| Cold (empty fingerprint cache) | 0.80 s |
| Warm | 0.45 s |

Warm scans reuse cached content hashes, so the remaining 0.45 s is file walking, `SKILL.md` reads, YAML parsing and grouping. The split between them hasn't been profiled yet.
