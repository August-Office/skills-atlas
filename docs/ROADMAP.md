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
- Backups, portable lockfiles.
- Optional Git sync to a user-owned repository.

## Phase 7: Release (packaging done; signing waits on credentials)

| Item | Status | Notes |
|---|---|---|
| Universal build | Done | `scripts/build-app.sh` builds arm64 and x86_64 separately and joins them with `lipo`. Checked locally with Command Line Tools. Falls back to native-only with a warning if cross-compiling fails. |
| App bundle metadata | Done | Bundle ID `io.github.teodorik.SkillsAtlas`, version from `VERSION`, build number from the commit count, developer-tools category, copyright, macOS 14 minimum. |
| DMG | Done | `scripts/make-dmg.sh`: LZFSE-compressed, Applications link, optional background. Mounted and checked locally. |
| Developer ID signing and notarisation | Written | Runs when `DEVELOPER_ID_APPLICATION` and notary credentials exist. Not run yet: needs an Apple Developer account. Ad-hoc signing checked locally. |
| Sparkle updates | Partial | Sparkle 2.10 embedded, **Check for Updates…** command, feed on GitHub Releases, automatic checks off until the person agrees. Checked locally that the framework loads and the updater starts. Needs the owner's EdDSA key (`packaging/sparkle`) and a public repository before the first release. |
| Release workflow | Written | `.github/workflows/release.yml` drafts a GitHub release with DMG, appcast, cask and checksums. Appcast generation checked locally with a throwaway key; the workflow itself hasn't run. |
| Homebrew cask | Written | `packaging/homebrew/skills-atlas.rb` passes `brew style`. Publish in a personal tap first; homebrew/cask needs notability and notarisation. See [RELEASING.md](RELEASING.md). |
| Documentation | Done | README, [INSTALL](INSTALL.md), [USAGE](USAGE.md), [PRIVACY](PRIVACY.md), [AGENTS](AGENTS.md) (generated from the registry), CONTRIBUTING, CHANGELOG, THIRD_PARTY_NOTICES. |
| Licence | Done | MIT. Third-party notices ship in the app bundle. |
| Performance profiling | Not started | See the baseline in [ARCHITECTURE.md](ARCHITECTURE.md). |

## Known limitations

- On Command Line Tools without Xcode, `import Testing` needs the workaround in `scripts/test.sh`.
- Copies installed before this change have no recorded fingerprint, so Atlas can't flag their local modifications.
- Codex plugin enabled state (`config.toml`) isn't read yet.
