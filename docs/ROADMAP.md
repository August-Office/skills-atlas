# Roadmap

Status as of 2026-11-24. "Done" means implemented, covered by tests, and checked on a real library where noted. Source code alone doesn't count.

## Phase 1: Foundation (done, except UI verification)

| Item | Status | Notes |
|---|---|---|
| Skill identity beyond name | Done | `SkillGrouping`: fingerprint, resolved folder and source decide identity. Same-named skills from different sources stay separate. Tested. On a real library of 295 skills, it splits only two genuine collisions. |
| Full-package fingerprint | Done | Covers every file, folder, link target and execute bit. `.git`, `.DS_Store` and `__MACOSX` are excluded. Tested. |
| Identical, modified and different copies | Done | `hasDifferentPackages` / `hasDifferentInstructions` / `versionCount`. Install receipts record a fingerprint, so `hasLocalModifications` works for copies Atlas installs from now on. |
| Installation transparency | Done | Review lists every file, including hidden ones, flags executables and links, and names excluded entries. Install refuses if the folder changed after review. |
| Availability states | Partial | `available` / `enabled` / `disabled` / `cached` / `unknown`. Only Claude plugins can be confirmed enabled so far. Codex `config.toml` and Gemini `extension-enablement.json` come in Phase 2. |
| Plugin caches kept separate | Done | Cache copies never split or merge identity, and never count toward version conflicts. |
| Filesystem monitoring | Done | Uses FSEvents with file-level events, relevance filtering and coalescing. A live FSEvents test covers it. Verified in the running app against a temporary home folder: a new skill, a newly created root and an edited supporting file each trigger a rescan, while transcript writes don't. |
| Actionable errors | Done | `ScanIssue` gives a kind, a path and a next step. Covers broken links, dangling `SKILL.md` links, unreadable folders, oversized packages and history failures. |
| CI | Written | `.github/workflows/ci.yml`. Not run yet, because nothing has been pushed. |

## Phase 2: Universal agent support (next)

[research/agent-directories.md](research/agent-directories.md) records verified directories for 21 agents, with sources.

Plan:

1. Replace the hardcoded `Agent` switch statements with an `AgentDefinition` registry. Each definition holds:
   - name and logo,
   - detection (config folder, app bundle ID, CLI),
   - global and project roots, with the scan depth and parent-walk behaviour of each,
   - shared roots,
   - plugin roots and how to read their enabled state,
   - activity source,
   - install folder.
2. Add verified agents: GitHub Copilot, Windsurf/Devin, Cline, Roo Code, Continue, Amp, Kiro, Factory Droid, Goose, Trae, Qwen Code, Augment, Antigravity, Pi, OpenHands, Zed.
3. Fix depth rules from the research:
   - Codex: up to 6 levels; skips hidden folders.
   - Claude Code: `<name>/SKILL.md` only.
   - OpenCode: 6 levels.
   - Amp: 5 levels.
   - Gemini: the root and its direct children.
4. Fix root coverage gaps:
   - Claude Code doesn't document reading `~/.agents/skills`.
   - Gemini reads `~/.agents/skills`.
   - Copilot reads `.github/skills` and `~/.copilot/skills`.
5. Add agent states: installed, configured, supported, not detected. Add custom agents and custom skill folders in Settings.
6. Persistent multi-project management. This replaces the single "Choose Project" setting.

T3 Code is an orchestration app with no skills folder of its own. Atlas shows the agents it runs, not T3 Code itself.

## Phase 3: Native experience

- Sidebar: Library (All, Discover, Updates, Activity, Health, Favourites, Recently Added), Agents, Projects.
- Sortable and filterable library.
- Inspector tabs: Versions, Security, Locations.
- Lightweight editor: frontmatter, Markdown preview, validation, templates.
- Command palette and keyboard workflows.

## Phase 4: Discovery and updates (core done; no UI yet)

Sources and constraints are in [research/activity-and-discovery.md](research/activity-and-discovery.md). Everything below is in AtlasCore only. The app still uses the Phase 1 skills.sh flow; wiring these APIs into the UI is open.

| Item | Status | Notes |
|---|---|---|
| `SkillSource` abstraction | Done | skills.sh, GitHub, git URL, ZIP, local folder. All resolve to a `StagedPackage` reviewed through `PackageInventory`. Tested. |
| skills.sh | Done (existing) | Uses the CLI's **undocumented** `/api/search` and `/api/download`. The documented `/api/v1` needs a Vercel token. Only source with popularity. |
| GitHub repositories | Done | One recursive trees call per listing; raw files verified against blob SHAs; links and submodules refused. Tested with a stubbed transport. Live smoke test (`ATLAS_NETWORK=1`) on 2026-11-24 listed 20 skills in anthropics/skills, quota 59/60 after one call. |
| Rate limits | Done | ETag cache (memory + optional disk), freshness window, quota and reset time in `GitHubRateLimitError`, batch checks stop at the first limit. Tested. |
| GitHub token | Written | `KeychainGitHubToken`. Not covered by tests (they don't touch the Keychain); no Settings UI yet. |
| Git URLs | Done | System git, no checkout, hooks off, transport allowlist, deadline. Tested against a local bare repository. ssh and https remotes not exercised in tests. |
| ZIP archives | Done | Own reader. Traversal, absolute paths, links, special files, duplicates, case collisions, entry-count and size bombs rejected. Tested, including an archive made by `ditto`. |
| Remote metadata | Done | Name, description, author, repository, licence, version, last updated (commit date), installs (skills.sh), `compatibility` verbatim (nil = unknown), installed status by provenance key and name. Repository-level licence isn't fetched (it would cost a REST call). |
| Provenance receipts | Done | Source kind, repository, path, ref, commit, tree SHA, version, dates, fingerprint. Old `catalog.json` decodes (tested). |
| Skills CLI lock files | Done | Global v3 and project v1–2, with offline local-modification checks. The `computedHash` port follows the CLI source but hasn't been checked against a real CLI-written hash. |
| Update checks and plans | Done | Tree SHA comparison, file and line diffs, local-modification state; `.update` refused on modified or unknown copies. Tested. |
| Backups, rollback, comparison | Done | Transactional `RENAME_SWAP`, pruning by count and size, pinned "keep both" backups, rollback with its own backup. Tested, including failures that must leave the original intact. |
| Atlas-applied updates and the CLI lock | Known gap | Atlas doesn't rewrite the `skills` CLI lock, so after Atlas updates a CLI-installed skill, `skills check` will still report an update. |
| Well-known (`/.well-known/agent-skills`) sources | Not started | |

## Phase 5: Intelligence

- Activity readers for Codex, OpenCode, Copilot and others, wherever their logs give reliable evidence. See [research/activity-and-discovery.md](research/activity-and-discovery.md):
  - Claude Code: typed `/skill` calls appear only as `<command-name>` messages, which the current reader misses.
  - Gemini CLI: the session folder layout has changed.
  - Codex: explicit `$skill` mentions are recorded. Skills the model picks itself can only be inferred from reads of `SKILL.md`, and must be labelled as inferred.
  - OpenCode: sessions are stored in SQLite.
  - Copilot CLI: has a `skill.invoked` event.
- Incremental activity index, stored only with consent.
- Health checks: invalid manifests, missing referenced files, suspicious scripts, prompt-injection patterns, dangerous `allowed-tools`.

## Phase 6: Portability

- Export library inventory, individual skills and collections. Import collections.
- Portable lockfiles. (Per-skill backups exist since Phase 4.)
- Optional Git sync to a user-owned repository.

## Phase 7: Release

- Performance profiling (see the baseline in [ARCHITECTURE.md](ARCHITECTURE.md)).
- Universal build, DMG.
- Developer ID signing and notarisation, once credentials are available.
- Sparkle updates, Homebrew Cask.
- Licence: requires the owner's decision.

## Known limitations

- On Command Line Tools without Xcode, `import Testing` needs the workaround in `scripts/test.sh`.
- Copies installed before this change have no recorded fingerprint, so Atlas can't flag their local modifications.
- Codex plugin enabled state (`config.toml`) isn't read yet.
