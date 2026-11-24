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

## Phase 4: Discovery and updates

Sources and constraints are in [research/activity-and-discovery.md](research/activity-and-discovery.md):

- The documented skills.sh `/api/v1` needs a Vercel token, so it isn't usable from a native app. Only the CLI's undocumented `/api/search` and `/api/download` work without one, and they may change without notice.
- GitHub's REST API allows 60 requests an hour without a token. Listing one repository's skills takes one recursive trees call.
- Skills CLI lock files record `skillFolderHash`, which is a git tree SHA.

- GitHub repositories, git URLs, ZIP archives (with extraction safety checks), and local folders.
- Provenance with commit, source path and package fingerprint.
- Update checks, line-level diffs, backups, rollback.
- Transactional updates that never overwrite local modifications silently.

## Phase 5: Intelligence

- Activity readers (Phase 5a, done in AtlasCore; see [ARCHITECTURE.md](ARCHITECTURE.md#activity)):
  - Claude Code: done, including typed `/skill` commands and subagent transcripts. Verified against real local transcripts.
  - Codex: done. `$skill` selections are observed; `SKILL.md` reads are labelled inferred. Verified against real local rollouts.
  - Gemini CLI: done for the JSONL layout and legacy `.json`. Built from Gemini CLI source; no local sessions to check against yet.
  - OpenCode: done for the v1 and v2 SQLite schemas, read-only. Built from source; not run against a real database yet.
  - Copilot CLI: done for `skill.invoked`. Built from the SDK schema; the folder layout is unverified.
  - Qwen Code: done. Built from source; not checked against real files yet.
  - Not yet: Cursor, Pi, Goose, Amp, Factory, VS Code Copilot Chat. Their logs give only heuristic or unverified evidence.
- Incremental activity index, stored only with consent: done (`ActivityIndex`, `activity.json`).
- Activity queries and local insights: done in AtlasCore (`ActivitySummary`, `ActivityInsights`).
- Activity UI: show observed and inferred counts separately, coverage per agent, the consent switch, and insights. The app still uses the older per-agent `ActivityReport`.
- Health checks: invalid manifests, missing referenced files, suspicious scripts, prompt-injection patterns, dangerous `allowed-tools`.

## Phase 6: Portability

- Export library inventory, individual skills and collections. Import collections.
- Backups, portable lockfiles.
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
