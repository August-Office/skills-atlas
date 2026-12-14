# Roadmap

Status as of 2026-12-05. "Done" means implemented, covered by tests, and checked on a real library where noted. Source code alone doesn't count.

## Phase 1: Foundation (done, except UI verification)

| Item | Status | Notes |
|---|---|---|
| Skill identity beyond name | Done | `SkillGrouping`: fingerprint, resolved folder and source decide identity. Same-named skills from different sources stay separate. Tested. On a real library of 295 skills, it splits only two genuine collisions. |
| Full-package fingerprint | Done | Covers every file, folder, link target and execute bit. `.git`, `.DS_Store` and `__MACOSX` are excluded. Tested. |
| Identical, modified and different copies | Done | `hasDifferentPackages` / `hasDifferentInstructions` / `versionCount`. Install receipts record a fingerprint, so `hasLocalModifications` works for copies Atlas installs from now on. |
| Installation transparency | Done | Review lists every file, including hidden ones, flags executables and links, and names excluded entries. Install refuses if the folder changed after review. |
| Availability states | Done | `available` / `enabled` / `disabled` / `cached` / `unknown`. Confirmed from Claude `enabledPlugins`, Codex `config.toml` (plugin tables, `_default`, `features.plugins` and `[[skills.config]]`, for the cached version Codex loads) and Gemini CLI `extension-enablement.json` (path overrides, plus `settings.json` switches). Skills inside Gemini extensions are now discovered. Anything Atlas can't settle stays `unknown`, such as `openai-curated` plugins while the remote catalog may replace them. Built from Codex and Gemini CLI source; tested with fixtures and checked against a real Codex config. |
| Plugin caches kept separate | Done | Cache copies never split or merge identity, and never count toward version conflicts. |
| Filesystem monitoring | Done | Uses FSEvents with file-level events, relevance filtering and coalescing. A live FSEvents test covers it. Verified in the running app against a temporary home folder: a new skill, a newly created root and an edited supporting file each trigger a rescan, while transcript writes don't. |
| Actionable errors | Done | `ScanIssue` gives a kind, a path and a next step. Covers broken links, dangling `SKILL.md` links, unreadable folders, oversized packages and history failures. |
| CI | Done | `.github/workflows/ci.yml` runs the tests, checks `docs/AGENTS.md`, builds the universal app and makes a DMG on every push to main and every pull request. |

## Phase 2: Universal agent support (mostly done)

[research/agent-directories.md](research/agent-directories.md) records verified directories for 27 agents, with sources.

Status, 2026-11-25:

- **Done.** All 27 agents are defined in one `AgentDefinition` registry (`AgentRegistry.swift`). Each definition has its name, maker, logo, detection (config folder, app bundle ID, command on `PATH`), roots with scan depth, shared roots, plugin layout, activity source and install folder. The depth rules and root coverage from the research are covered by tests. States are configured, installed, supported and not detected. Custom agents and skill folders are added in Settings.
- **Not done.** `walksParents` is recorded but no scan uses it. Walking ancestor folders would list one skill under several projects, so it needs a design first. Plugin roots exist only for Claude, Gemini and Codex, because the research doesn't say how the others store enabled state. The Devin CLI's extra read folders (`.github`, `.claude`, `.codex`, `.kiro`) are left out because they conflict with the rule that a `.github/skills` skill belongs to Copilot alone.
- **Persistent multi-project management** is below.

| Item | Status | Notes |
|---|---|---|
| Saved projects | Core done | `ProjectStore.swift`: `projects.json` in the state folder with id, name, path, optional bookmark, group, tags, pin and order. Add, rename, update, relocate, remove. A damaged file is reported, never overwritten. Tested. |
| Migration from `projectFolder` | Core done | `migrateLegacyProjectFolder(_:)` runs once; the app passes the `UserDefaults` value. Not wired into the app yet. |
| Unavailable folders | Core done | `availability(of:)`: moved (bookmark resolves elsewhere), drive not connected, missing, not a folder, unreadable, each with recovery actions. Scans skip and report them. |
| Monorepo scopes | Core done | `projectScopes(_:)` finds nested folders with agent skill folders (such as `packages/web/.claude/skills`) to depth 4, skipping hidden, dependency and build folders. |
| Multi-project scan | Core done | `scan(projects:)` returns one `ProjectCatalog`; project copies carry `projectID`. Each scope is a separate `scan(project:)` call, so personal roots are rescanned per scope (cheap with the fingerprint cache, not yet profiled with many projects). |
| Availability matrix | Core done | `AvailabilityMatrix`: skill × agent × scope with fingerprints, versions and differing copies. |
| Copy between projects | Core done | `copySkill(_:to:project:replaceExisting:)` through the install pipeline. Identical copy: no-op. Different copy: `SkillConflictError` unless replacing, which backs up first. |
| UI | Partial | Sidebar Projects section with rename, locate and remove. Skills Across Projects matrix (File menu or a project's context menu) with filter, per-agent view and differing-copy markers. Copy to Project from a skill's context menu, with a Replace step for conflicts. Not built: project groups, tags and pins. |

T3 Code is an orchestration app with no skills folder of its own. Atlas shows the agents it runs, not T3 Code itself.

## Phase 3: Native experience

- Sidebar: Library (Home, All Skills, Favourites), collapsible Library Tools (Updates, Activity, Health, Multiple Versions, Plugin Cache), Projects and Agents. Home includes Skills.sh search and Featured Collections; Recently Added is a switch in All Skills.
- Sortable and filterable library.
- Inspector tabs: Versions, Security, Locations.
- Lightweight editor: frontmatter, Markdown preview, validation, templates.
- Command palette and keyboard workflows. Done: Quick Find (⌘F, or your own shortcut from any app).

## Phase 4: Discovery and updates

UI done: Updates section (explicit check, review sheet with file and line diffs, decisions for edited copies, optional Keychain GitHub token), Versions tab (source record, earlier versions with compare and restore, back up now, compare with other copies), and Add From Source in Discover (GitHub, git, ZIP, folder) feeding the install review. A live check of this Mac's 51 GitHub-sourced skills across 8 repositories completed with no failures (2026-11-24). The Updates screen also shows the remaining GitHub request allowance, and Update All Without Local Changes previews every diff before anything is applied.

Sources and constraints are in [research/activity-and-discovery.md](research/activity-and-discovery.md). The table below covers AtlasCore; the app screens above are built on it.

| Item | Status | Notes |
|---|---|---|
| `SkillSource` abstraction | Done | skills.sh, GitHub, git URL, ZIP, local folder. All resolve to a `StagedPackage` reviewed through `PackageInventory`. Tested. |
| skills.sh | Done (existing) | Uses the CLI's **undocumented** `/api/search` and `/api/download`. The documented `/api/v1` needs a Vercel token. Only source with popularity. |
| GitHub repositories | Done | One recursive trees call per listing; raw files verified against blob SHAs; links and submodules refused. Tested with a stubbed transport. Live smoke test (`ATLAS_NETWORK=1`) on 2026-11-24 listed 20 skills in anthropics/skills, quota 59/60 after one call. |
| Rate limits | Done | ETag cache (memory + optional disk), freshness window, quota and reset time in `GitHubRateLimitError`, batch checks stop at the first limit. Tested. |
| GitHub token | Done | `KeychainGitHubToken`, set in Settings → GitHub or from Updates. Not covered by tests (they don't touch the Keychain). |
| Git URLs | Done | System git, no checkout, hooks off, transport allowlist, deadline. Tested against a local bare repository. ssh and https remotes not exercised in tests. |
| ZIP archives | Done | Own reader. Traversal, absolute paths, links, special files, duplicates, case collisions, entry-count and size bombs rejected. Tested, including an archive made by `ditto`. |
| Remote metadata | Done | Name, description, author, repository, licence, version, last updated (commit date), installs (skills.sh), `compatibility` verbatim (nil = unknown), installed status by provenance key and name. Repository-level licence isn't fetched (it would cost a REST call). |
| Provenance receipts | Done | Source kind, repository, path, ref, commit, tree SHA, version, dates, fingerprint. Old `catalog.json` decodes (tested). |
| Skills CLI lock files | Done | Global v3 (v1 and v2 migrated on read, as the CLI does since 1.10.0) and project v1–2, with offline local-modification checks. The `computedHash` port matches a hash written by `skills@1.9.0` and `skills@1.10.1`. The writer sorts keys like 1.10.1. |
| GitHub CLI (`gh skill`) installs | Done | Read from the `github-*` keys gh writes into `SKILL.md` metadata. Installer, provenance, update checks that follow gh's ref rules, pinned copies, local-edit detection, and the metadata rewritten after an Atlas update. Built from cli/cli source; not checked against a real `gh skill` install yet. |
| Upstream removals and additions | Done | After an update check: skills removed upstream (verified like the CLI's `--prune`), moved, and new in the repository. No extra GitHub REST calls. |
| Update checks and plans | Done | Tree SHA comparison, file and line diffs, local-modification state; `.update` refused on modified or unknown copies. Tested. |
| Backups, rollback, comparison | Done | Transactional `RENAME_SWAP`, pruning by count and size, pinned "keep both" backups, rollback with its own backup. Tested, including failures that must leave the original intact. |
| Atlas-applied updates and the CLI lock | Done | Update, rollback and restore rewrite the matching lock entry (global v3, project v2) in the CLI's own format. Damaged, unknown-version and v1 locks are left alone with a note. Only entries for folders under `.agents/skills` are matched. |
| Well-known (`/.well-known/agent-skills`) sources | Done | `WellKnownSource`: discovery RFC v0.2.0 (`skill-md` and `archive` entries, `.zip` and `.tar.gz`, sha256 digests enforced) with a v0.1 fallback that warns there are no checksums. Paste a site address in Install From a Source. Tested with a stubbed transport; a live check (`ATLAS_NETWORK=1`) listed and staged docs.langchain.com on 2026-11-25. Updates by digest are done: check, review, apply with a backup, restore, and Skills CLI lock sync (`wellKnownDigest`), for Atlas receipts and CLI entries. v0.1 sites have no digests and show Can't Check. Skills.sh pack links (`skills.sh/p/<id>`) are read as a legacy index under the pack path, with the CLI's source-pointer rules. |

## Phase 5: Intelligence

- Activity readers (Phase 5a, done in AtlasCore; see [ARCHITECTURE.md](ARCHITECTURE.md#activity)):
  - Claude Code: done, including typed `/skill` commands and subagent transcripts. Verified against real local transcripts.
  - Codex: done. `$skill` selections are observed; `SKILL.md` reads are labelled inferred. Verified against real local rollouts.
  - Gemini CLI: done for the JSONL layout and legacy `.json`. Built from Gemini CLI source; no local sessions to check against yet.
  - OpenCode: done for the v1 and v2 SQLite schemas, read-only. Built from source; not run against a real database yet.
  - Copilot CLI: done for `skill.invoked`. Built from the SDK schema; the folder layout is unverified.
  - Qwen Code: done. Built from source; not checked against real files yet.
  - Not yet: Grok Build, Pi, Goose, Amp, Factory, VS Code Copilot Chat. Their logs give only heuristic or unverified evidence.
- Incremental activity index, stored only with consent: done (`ActivityIndex`, `activity.json`).
- Activity queries and local insights: done in AtlasCore (`ActivitySummary`, `ActivityInsights`).
- Activity UI: done. Activity section with observed, inferred and failed counts, usage over time, breakdowns, insights, coverage per agent, and the consent switch. Checked against real local history.

### Health and security (Phase 5b)

| Item | Status | Notes |
|---|---|---|
| Manifest validation | Done | `ManifestValidator` checks the [Agent Skills specification](https://agentskills.io/specification) rules for name, description, compatibility and metadata. It also reports unknown fields, YAML errors with line numbers, encoding problems, empty or long bodies, and referenced files that are missing. Tested. |
| Security review | Done | `Library.securityReview(folder:)` runs on installed and staged packages. It checks package contents, script patterns, prompt injection, invisible characters, `allowed-tools`, `model`, `hooks` and size. Findings have stable IDs and point at a file and line. Tested with true-positive and false-positive fixtures. See [SECURITY.md](SECURITY.md). |
| Library health | Done | `Library.health(for:context:)` reports version conflicts, duplicates, scan issues, missing metadata and references, oversized packages, name collisions, cache-only skills, unsupported configurations, updates and security findings. Runs off the main thread, can be cancelled, and caches per package by fingerprint. Tested. |
| Real-library check | Done | 2026-11-24, on 295 skills and 317 packages, including the Codex plugin cache. Cold run 3.4 s, warm 0.01 s. Rules were tuned to cut noise: quoted attack examples, negated phrases, `__pycache__`, cross-skill links and emoji joiners. |
| Outdated skills | Done | Health lists skills with a newer version found by the last update check in the Updates tab. Health never checks GitHub itself, so the list stays empty until a check runs in the session. |
| UI | Done | Health section grouped by severity and kind, with counts, skill links, file and line, Reveal in Finder, a severity filter and the list of checks. It re-runs when the library changes and stops when you leave. The Security tab reviews each copy and opens read-only excerpts that spell out invisible characters. The install sheet reviews folders, staged downloads and directory packages before install, and critical findings need Install Anyway. Checked against the real library at 920 and 1180 pt in light and dark. The sidebar badges Health with critical and warning findings, from a background pass after each scan. |

## Phase 6: Portability

| Item | Status | Notes |
|---|---|---|
| Collections | Core done | Named sets of skills by identity (name, source, fingerprint, picked folder) in `collections.json`. Applying one produces an `InstallPlan` (install / already present / conflict / unavailable); `execute(_:replacing:)` runs it. Tested. |
| Inventory export | Core done | `exportInventory` writes JSON and Markdown: skills, copies, agents, scopes, sources, fingerprints, versions. No file contents. |
| Skill export | Core done | `exportSkill` as a folder or a zip (`ditto`), without `.git`, `.DS_Store` or `__MACOSX`, checked against the reviewed fingerprint. |
| Collection export and import | Core done | `.atlascollection` manifest, or `.atlascollection.zip` with bundled packages. Import checks format, names, paths, sizes, links and every package fingerprint, then plans; nothing installs by itself. Tampered bundles are rejected (tested). |
| Project lockfile | Core done | `skills-atlas.lock.json` (format in [ARCHITECTURE.md](ARCHITECTURE.md)). Generate, write on request, verify drift. Reads the Skills CLI's `skills-lock.json` without writing it. |
| Backups | Core done | `backupManagedSkills(to:)` zips every Atlas-installed copy with a manifest. `prepareRestore(from:)` plans the restore; copies that differ, including local edits, are replaced only when picked, after a backup. |
| Sync | Investigated | [SYNC.md](SYNC.md): keep iCloud bundles; recommend a user-owned Git repository driven by collection export/import; shared folders as read-only sources. No networked code. |
| UI | Done | File menu: Collections, Import Collection, Compare Skills Across Projects, Export Library Inventory (save panel, JSON and Markdown), Export Skill (zip or folder), Back Up and Restore. Collections window: create, rename, describe, delete, add and remove skills, Apply To, export as manifest or with skill files. Skill context menu: Add to Collection, Copy to Project, Export Skill. Shared plan review sheet grouped into conflicts, installs, already there and unavailable, with per-conflict Replace and whether the existing copy has edits, then a results summary. Project context menu: Write Lockfile (preview first) and Verify Lockfile (drift report). Checked in light and dark at 920 and 1180 pt with `ATLAS_SNAPSHOT_ONLY=portability`. Execution paths rely on core tests; not clicked through against real folders. |

## Phase 7: Release (packaging done; signing waits on credentials)

| Item | Status | Notes |
|---|---|---|
| Universal build | Done | `scripts/build-app.sh` builds arm64 and x86_64 separately and joins them with `lipo`. Checked locally with Command Line Tools. Falls back to native-only with a warning if cross-compiling fails. |
| App bundle metadata | Done | Bundle ID `com.augustoffice.SkillsAtlas`, version from `VERSION`, build number from the commit count, developer-tools category, copyright, macOS 14 minimum. |
| DMG | Done | `scripts/make-dmg.sh`: LZFSE-compressed, Applications link, optional background. Mounted and checked locally. |
| Developer ID signing and notarisation | Written | Runs when `DEVELOPER_ID_APPLICATION` and notary credentials exist. Not run yet: needs an Apple Developer account. Ad-hoc signing checked locally. |
| Sparkle updates | Partial | Sparkle 2.10 embedded, **Check for Updates…** command, feed on GitHub Releases, automatic checks off until the person agrees. Checked locally that the framework loads and the updater starts. Needs the owner's EdDSA key (`packaging/sparkle`) and a public repository before the first release. |
| Release workflow | Written | `.github/workflows/release.yml` drafts a GitHub release with DMG, appcast, cask and checksums, and fails early naming any missing secret. Appcast generation checked locally with a throwaway key; the workflow itself hasn't run. |
| Homebrew cask | Written | `packaging/homebrew/skills-atlas.rb` passes `brew style`. Published through `august-office/tap`; homebrew/cask needs notability and notarisation. See [RELEASING.md](RELEASING.md). |
| Documentation | Done | README, [INSTALL](INSTALL.md), [USAGE](USAGE.md), [PRIVACY](PRIVACY.md), [AGENTS](AGENTS.md) (generated from the registry), CONTRIBUTING, CHANGELOG, THIRD_PARTY_NOTICES. |
| Licence | Done | MIT. Third-party notices ship in the app bundle. |
| Performance profiling | In progress | Benchmarks behind `ATLAS_BENCHMARK=1` (synthetic library of about 900 skills, plus this Mac's library read-only) and perf harness modes `quickfind` and `cache`. Project scans went from 730 to 404 ms on five projects, and a Quick Find query from 18 to 8 ms on 1,000 skills. Left: Health cold time (about 0.8 s on 430 packages) and activity-summary work on the main actor (14 to 24 ms). |

## Phase 8: Agent access and CI (core done)

| Item | Status | Notes |
|---|---|---|
| MCP server | Done | `atlas mcp` on the official MCP Swift SDK (0.12): `list_skills`, `get_skill`, `read_skill_file`, `review_skill`, `library_health`, `list_agents`, all read-only and annotated as such. Tested in-process with the SDK's in-memory transport, and over stdio against this Mac's library (list 0.5 s, cold health 4.5 s). |
| Connecting agents | Done | Settings → MCP for Claude Code, Codex, Grok Build, Gemini CLI and Devin. Preview, backup, one entry, links followed, permissions kept, result read back before writing. Connect then disconnect on copies of this Mac's real files left four byte-identical; Grok Build's hand-formatted file kept its content but not its inline arrays. Not run against the live files. |
| Atlas Check | Done | `atlas check` with text, JSON, GitHub and SARIF output. `action.yml` at the repository root; **Add Atlas Check Workflow…** on projects. The action hasn't run on GitHub yet: it needs the repository to be public and a `v0.1.0` tag. |
| Hardening | Done | Secret redaction, hidden-file refusal, link-safe reads and session caps in the server; `--no-file-contents`; link-following and fail-on-missing-path in `atlas check`; strict parse before any settings write; running-agent warning and removed-entry detection; shell variables for settings locations; commit-pinned workflow in release builds. |
| Not built | | OpenCode and VS Code connections (their files allow comments, and their documented formats disagree between versions); shell variables in library scanning; MCP tools for activity and updates; a Linux build of `atlas` for cheaper CI runners. |

## Known limitations

- Opening a long skill list (over about 200 rows, including **Plugin Cache**) logs one AppKit warning: "reentrant operation in its NSTableView delegate". It doesn't crash, but Apple says it will become an assertion. The stack has no Atlas code: it comes from AppKit's automatic row heights inside SwiftUI's list update. A bare `List` in this app's window triggers it, a `LazyVStack` doesn't, and a minimal SwiftUI app with 1,000 rows doesn't. `ATLAS_PERF=cache` with a fixture reproduces it. Next step: find the window-level setting that triggers it, or move long lists to an explicitly sized table.

- On Command Line Tools without Xcode, `import Testing` needs the workaround in `scripts/test.sh`.
- Enabled state reads only user-level settings. Codex managed, system and project config layers, `-c` overrides and profiles, and Gemini system settings and `-e` flags aren't read, and Codex's remote plugin installs show as `unknown`.
