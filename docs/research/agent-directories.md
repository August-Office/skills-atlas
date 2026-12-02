# Agent Skills discovery: per-agent directory research

Research date: 2026-11-24. Platform focus: macOS.

## Evidence labels

- **verified (docs)**: stated in the vendor's official documentation, fetched today.
- **verified (source)**: read in the vendor's official source repository, fetched today with `gh api`.
- **from vercel-labs/skills only**: taken only from `vercel-labs/skills` `src/agents.ts`. That file lists where the `skills` installer *writes* and how it *detects* an agent. It is not a full list of what the agent reads.
- **observed locally**: seen on this Mac (directory present, or `CFBundleIdentifier` read from the app's Info.plist). It confirms a path exists. It does not prove the agent reads it.
- **unverified**: general knowledge that I did not confirm today. Treat it as a hint only.

Paths use `~` for `$HOME`. "Project" paths are relative to the repo root or working directory.

---

## Summary table

| Agent | Status | Global dirs (macOS) | Project dirs | Reads `.agents/skills`? | Plugin / extension skill dirs | Detection | Main sources |
|---|---|---|---|---|---|---|---|
| **Codex (OpenAI)** | Supported | `~/.agents/skills`; `$CODEX_HOME/skills` (deprecated, still read); `$CODEX_HOME/skills/.system` (bundled); `/etc/codex/skills` (admin) | `.agents/skills` in every dir from cwd up to the project root; `.codex/skills` (project config layer) | Yes, project and global (primary location) | `$CODEX_HOME/plugins/cache/<marketplace>/<plugin>/<version>/`; enable state in `config.toml` `[plugins."<plugin>@<marketplace>"] enabled` | `~/.codex` or `$CODEX_HOME`, `/etc/codex`, CLI `codex` | learn.chatgpt.com/docs/build-skills; openai/codex source |
| **Claude Code** | Supported | `$CLAUDE_CONFIG_DIR/skills` (default `~/.claude/skills`); `~/.claude/skills/synced` (claude.ai sync); managed `/Library/Application Support/ClaudeCode/.claude/skills` | `.claude/skills` in cwd and every parent up to the repo root (or worktree root); nested `<subdir>/.claude/skills` loaded lazily; `--add-dir` dirs | Not documented (no) | `~/.claude/plugins/cache/<mkt>/<plugin>/<ver>/skills/`; `~/.claude/plugins/synced/`; skills-dir plugins (`.claude-plugin/plugin.json` inside a skills dir); `enabledPlugins` in settings | `~/.claude` / `$CLAUDE_CONFIG_DIR`, `~/.claude.json`, CLI `claude` | code.claude.com/docs/en/skills, /plugins/loading, /claude-directory |
| **Cursor, now Grok Build** | Supported | `~/.cursor/skills`, `~/.agents/skills`, `~/.claude/skills`, `~/.codex/skills`; `~/.cursor/skills-cursor` (built-in, observed locally and in T3 Code source) | `.cursor/skills`, `.agents/skills` (anywhere in the repo), `.claude/skills`, `.codex/skills` | Yes | Plugins (`.cursor-plugin/plugin.json` + `skills/`); local dev at `~/.cursor/plugins/local/<name>`; install dir and enable state not documented | `~/.cursor`, `/Applications/Cursor.app` (bundle `com.todesktop.230313mzl4w4u92`) | cursor.com/docs/context/skills, /docs/plugins |
| **Gemini CLI** | Supported (`skills.enabled` defaults to true) | `~/.gemini/skills`, `~/.agents/skills` (home can be overridden with `GEMINI_CLI_HOME`) | `.gemini/skills`, `.agents/skills` (workspace root only; only in trusted folders) | Yes | `~/.gemini/extensions/<ext>/skills/`; enable state in `~/.gemini/extensions/extension-enablement.json` | `~/.gemini`, CLI `gemini` | geminicli.com/docs/cli/skills; google-gemini/gemini-cli source |
| **OpenCode** | Supported | `~/.config/opencode/skills`, `~/.claude/skills`, `~/.agents/skills` | `.opencode/skills`, `.claude/skills`, `.agents/skills`, from cwd up to the project root | Yes | Extra dirs or HTTP catalogs via the `skills` array in `opencode.json` | `~/.config/opencode`, CLI `opencode` | opencode.ai/docs/skills |
| **GitHub Copilot (CLI)** | Supported | `$COPILOT_HOME/skills` (default `~/.copilot/skills`), `~/.agents/skills` | `.github/skills`, `.agents/skills`, `.claude/skills`, plus parent dirs ("inherited") | Yes | `~/.copilot/installed-plugins/<mkt>/<plugin>/skills/`, `.../_direct/<id>/`; `COPILOT_SKILLS_DIRS` | `~/.copilot`, CLI `copilot` | docs.github.com Copilot CLI plugin reference, add-skills |
| **GitHub Copilot (VS Code)** | Supported | `~/.copilot/skills`, `~/.claude/skills`, `~/.agents/skills` | `.github/skills`, `.claude/skills`, `.agents/skills` | Yes | VS Code extensions via the `chatSkills` contribution point | VS Code `com.microsoft.VSCode` (unverified) | code.visualstudio.com/docs/copilot/customization/agent-skills |
| **GitHub Copilot (cloud agent)** | Supported | Dotfiles repo `.copilot/skills` | `.github/skills`, `.claude/skills`, `.agents/skills` | Yes | n/a | n/a (cloud) | docs.github.com about-agent-skills |
| **Windsurf, now Devin Desktop** | Supported | `~/.config/devin/skills`, `~/.agents/skills`, `~/.codeium/windsurf/skills` (legacy) | `.devin/skills`, `.agents/skills`, `.windsurf/skills` (legacy); Devin CLI also reads `.claude/skills`, `.github/skills`, `.codex/skills`, `.kiro/skills` | Yes | Devin plugins (`devin plugins` command); disk layout not checked | `/Applications/Devin.app` (bundle still `com.exafunction.windsurf`), `~/.codeium/windsurf`, `~/.config/devin`, CLI `devin` | docs.devin.ai desktop/cascade/skills, cli skills, read-config-from |
| **Cline** | Supported | `~/.cline/skills`, `~/.agents/skills` (source) | `.clinerules/skills`, `.cline/skills`, `.claude/skills`, `.agents/skills` (source; cwd only) | Yes per source, no per docs | Agent Plugins under `.agents/plugins`; Cline plugins under `.cline/plugins` | `~/.cline`, VS Code extension `saoudrizwan.claude-dev` (unverified) | docs.cline.bot/features/skills; cline/cline source |
| **Roo Code** | Supported | `~/.roo/skills`, `~/.roo/skills-<mode>`, `~/.agents/skills`, `~/.agents/skills-<mode>` | `.roo/skills`, `.roo/skills-<mode>`, `.agents/skills`, `.agents/skills-<mode>` | Yes | None documented | `~/.roo`, VS Code extension | roocodeinc.github.io/Roo-Code/features/skills |
| **Continue** | Supported in source; no published docs page found | `~/.continue/skills` (`CONTINUE_GLOBAL_DIR` override) | `.continue/skills`, `.claude/skills` | No | None | `~/.continue`, CLI `cn` | continuedev/continue source |
| **Amp** | Supported | `~/.config/agents/skills`, `~/.agents/skills`, `~/.config/amp/skills`, `~/.claude/skills`, `~/.claude/plugins/cache/` | `.agents/skills`, `.claude/skills` in the project and searched parents | Yes | Amp plugins `.amp/plugins/`, `~/.config/amp/plugins/`; skills as `<plugin>:<skill>`; hosted personal/workspace skill repos | `~/.config/amp`, CLI `amp` | ampcode.com/docs/customize/skills, /plugins |
| **Kiro** | Supported (IDE and CLI) | `~/.kiro/skills` | `.kiro/skills` | Not documented | "Powers" (MCP + knowledge bundles) | `~/.kiro`, `Kiro.app`, CLI `kiro-cli` | kiro.dev/docs/skills |
| **Factory Droid** | Supported | `~/.factory/skills`, `~/.agents/skills`, `~/.agent/skills` | `.factory/skills`, folder-specific `<area>/.factory/skills`, `.agents/skills`, `.agent/skills` | Yes | Plugins `skills/<name>/SKILL.md` (Droid and Claude Code layouts); `enabledPlugins`; cache path not documented | `~/.factory`, CLI `droid` | docs.factory.com/cli/configuration/skills, /plugins |
| **Goose** | Supported (built-in Skills extension, on by default) | `~/.agents/skills`, `~/.config/goose/skills`, `~/.claude/skills`, `~/.config/agents/skills` | `.agents/skills`, `.goose/skills`, `.claude/skills` (cwd) | Yes | `~/.agents/plugins/<plugin>/skills/` and project plugins | `~/.config/goose`, `Goose.app`, CLI `goose` | goose docs using-skills; aaif-goose/goose source |
| **Trae** | Supported | `~/.trae/skills` | `.trae/skills` | Not documented | none documented | `~/.trae`, Trae.app | docs.trae.ai/ide/skills |
| **Qwen Code** | Supported | `~/.qwen/skills`, `~/.agents/skills` | `.qwen/skills`, `.agents/skills` | Yes | Extensions' `skills/` dir (`qwen-extension.json`) | `~/.qwen`, CLI `qwen` | qwenlm.github.io/qwen-code-docs/en/users/features/skills |
| **Augment (Auggie CLI)** | Supported | `~/.augment/skills`, `~/.claude/skills`, `~/.agents/skills` | `.augment/skills`, `.claude/skills`, `.agents/skills` in cwd and parents up to the git root | Yes | None documented; `skills` array in settings.json | `~/.augment`, CLI `auggie` | docs.augmentcode.com/cli/skills |
| **Google Antigravity** | Supported (App, IDE, CLI) | `~/.gemini/config/skills`; CLI also `~/.gemini/antigravity-cli/skills`, `~/.gemini/skills`; IDE legacy `~/.gemini/antigravity/skills` | `.agents/skills` (App: plus parents up to the repo root); legacy `.agent/skills` | Project yes; global `~/.agents/skills` no | CLI: `~/.gemini/config/plugins/<plugin>/skills/` | `~/.gemini/antigravity`, `~/.gemini/antigravity-cli`, `Antigravity.app`, CLI `agy` (vercel) | antigravity.google/docs/skills |
| **Pi** | Supported | `$PI_CODING_AGENT_DIR/skills` (default `~/.pi/agent/skills`), `~/.agents/skills` | `.pi/skills`, `.agents/skills` from cwd through ancestors to the repo root | Yes | Pi packages (npm/git) declared in `settings.json` `packages` | `~/.pi/agent`, CLI `pi` | pi-mono docs skills.md, configuration.md |
| **OpenHands** | Supported | `~/.agents/skills`, `~/.openhands/skills`, `~/.openhands/microagents` (legacy), `~/.openhands/skills/installed/` | `.agents/skills`, `.openhands/skills`, `.openhands/microagents` (legacy) | Yes | SDK plugin discovery | `~/.openhands`, CLI `openhands` | docs.openhands.dev/overview/skills; OpenHands/software-agent-sdk source |
| **Zed** (extra) | Supported | `~/.agents/skills` | `<worktree>/.agents/skills` (trusted worktrees only) | Yes | n/a | `~/.config/zed`, Zed.app | zed.dev/docs/ai/skills |
| **T3 Code** | Orchestrator; no skills directory of its own | n/a | n/a | n/a (probes each provider's dirs) | n/a | `/Applications/T3 Code (Beta).app` (`com.t3tools.t3code`), `~/.t3` | pingdotgg/t3code source |

---

## 1. Codex (OpenAI)

**Status: supported.** Verified (docs): https://learn.chatgpt.com/docs/build-skills (developers.openai.com/codex/skills redirects there with a 308).

**Global (user) dirs.**
- `$HOME/.agents/skills`: the documented user location. Verified (docs, source).
- `$CODEX_HOME/skills` (default `~/.codex/skills`): still scanned. The source comment reads "Deprecated user skills location (`$CODEX_HOME/skills`), kept for backward compatibility". Verified (source: `codex-rs/ext/skills/src/host_roots.rs`).
- `$CODEX_HOME/skills/.system`: bundled system skills (`skill-creator`, `skill-installer`), written from the embedded copy. Verified (source: `codex-rs/skills/src/lib.rs`, `system_cache_root_dir`). Observed locally (`~/.codex/skills/.system` exists).
- `/etc/codex/skills`: admin scope, from the System config layer. Verified (docs, source).
- Env: `CODEX_HOME` moves `skills/`, `skills/.system`, `plugins/cache`, and `config.toml`. `~/.agents/skills` always uses `$HOME`. Verified (source). Note: the Devin docs say Devin ignores `CODEX_HOME` when it imports Codex skills.

**Project dirs.**
- `.agents/skills` in every directory from cwd up to the project root. The root is found with project-root markers (default `.git`). With no markers configured, only cwd is checked. Verified (docs, source: `repo_agents_skill_roots`, `find_project_root`).
- `<dir>/.codex/skills` for each project config layer (`.codex/` folders), Repo scope. Verified (source).
- Scan depth: recursive up to `MAX_SCAN_DEPTH = 6` levels, at most 2000 dirs per root. Hidden directories are skipped. Directory symlinks are followed for User, Repo, and Admin scopes but not System. Verified (source: `ext/skills/src/loader/mod.rs`, `discovery.rs`, `host.rs`).
- Same-named skills are not merged; both can appear. Verified (docs).

**Other agents' dirs:** does not read `.claude/skills`. Verified (source: no such root).

**Plugins.**
- Cache: `$CODEX_HOME/plugins/cache/<marketplace>/<plugin>/<version>/`. Data: `$CODEX_HOME/plugins/data`. Remote install metadata: `.codex-remote-plugin-install.json`. Verified (source: `core-plugin-common/src/installed.rs`, `core-plugins/src/store.rs`, `exec-server/.../capability_locations.rs`).
- Enabled state lives in `config.toml` under `[plugins."<plugin>@<marketplace>"] enabled = true|false`. `[plugins._default] enabled` sets the default. Verified (source: `core/config.schema.json`, `config/src/plugin_edit.rs`).

**Detection.** `~/.codex` or `$CODEX_HOME`, `/etc/codex`. vercel-labs also uses these. CLI binary `codex` (unverified). A Codex desktop app may exist; its bundle id is unverified.

**Disable.**
- `[[skills.config]]` entries in `~/.codex/config.toml` with `enabled = false` and a `path` (to the SKILL.md) or `name` selector. The last match wins. Verified (docs, schema).
- `[skills.bundled] enabled = false` turns off system skills (in a trusted project's `.codex/config.toml` too). Verified (docs, schema).
- Also in the schema: `skills.include_instructions` and `skills.max_context_tokens`. Verified (source).

**vercel-labs comparison.** vercel lists project `.agents/skills` and global `~/.agents/skills`, which matches. It does not list the `$CODEX_HOME/skills` read path.

## 2. Claude Code

**Status: supported.** Verified (docs): https://code.claude.com/docs/en/skills

**Global dirs.**
- `~/.claude/skills/<name>/SKILL.md`. Verified (docs).
- `CLAUDE_CONFIG_DIR` relocates every `~/.claude` path, including `skills/` and `plugins/`. Verified (docs: claude-directory page, "If you set CLAUDE_CONFIG_DIR, every ~/.claude path on this page lives under that directory instead").
- `~/.claude/skills/synced/`: skills synced from claude.ai. Removed ones go to `~/.claude/skills/.trash/`. Verified (docs). Observed locally.
  - Layout: observed locally on 2026-12-02 as `synced/<uuid>_<uuid>/<skill>/SKILL.md`, one folder per account and organization. Beside the skills are `.staging/` (leftover `SKILL.md` files from syncs in progress), `.last-complete-round` and `manifest.json` (a `skills` list with `skillId`, `name`, `description`); next to the id folder is an empty `.bucket-<id>` file. The docs name only `synced/`, so the nested folder is not documented. Atlas scans two levels, so `synced/<skill>` and `synced/<id>/<skill>` both work, and skips hidden folders.
- Enterprise: `.claude/skills/` inside the managed settings dir, which is `/Library/Application Support/ClaudeCode/` on macOS (`/etc/claude-code/` on Linux). Verified (docs: skills table plus the managed-settings page).

**Project dirs.**
- `.claude/skills` in the start dir and every parent up to the repo root. In a linked git worktree the search stops at the worktree root; v2.1.277+ falls back to the main checkout's skills when the worktree has no root `.claude/skills`. Verified (docs).
- Nested `<subdir>/.claude/skills` does not load at startup. It loads the first time Claude reads or edits a file in that subdir, and is namespaced like `/apps/web:deploy`. No max depth is documented. Verified (docs).
- `--add-dir` / `/add-dir` directories: their `.claude/skills` are loaded. `permissions.additionalDirectories` does not load skills. Verified (docs).
- Skill layout is `<root>/<skill-name>/SKILL.md` (one level). The docs do not describe recursive category folders.

**Other agents' dirs:** `.agents/skills` is not mentioned in the docs. Treat it as not read. Claude Code does read `AGENTS.md` for instructions, which is a separate feature.

**Plugins.** Verified (docs: /plugins/loading, /plugins-reference).
- Plugins root: `~/.claude/plugins`. `CLAUDE_CODE_PLUGIN_CACHE_DIR` overrides it, except for `synced/` and `.trash/`.
  - `cache/<marketplace>/<plugin>/<version>/`: the plugin files. Skills are in `skills/<name>/SKILL.md`, in extra dirs from the manifest `skills` field, or in a root `SKILL.md` (single-skill plugin).
  - `marketplaces/<name>/`: cloned marketplaces. `installed_plugins.json` records `scope`, `installPath`, and `version`. `known_marketplaces.json` (and `known_marketplaces_claudeai.json`) record marketplaces.
  - `synced/`: plugins synced from claude.ai (id `<name>@synced`). Observed locally on 2026-12-02: `synced/<uuid>_<uuid>/` holds only `.marketplaces.json` and `.last-complete-round`, with no `SKILL.md` anywhere. Atlas has nothing to miss there today, and the layout of a synced plugin that does ship skills is unverified.
- Skills-dir plugins: a folder with `.claude-plugin/plugin.json` under `~/.claude/skills/` or the project `.claude/skills/` loads as `<name>@skills-dir`. Unlike plain skills, these are not found in parent dirs.
- Marketplace plugins whose source is a local directory load in place from that path, not from the cache.
- Enabled state: `enabledPlugins: { "<name>@<marketplace>": true|false }`. Sources from lowest to highest precedence: `--add-dir` settings, `~/.claude/settings.json`, `.claude/settings.json`, `.claude/settings.local.json`, the `--settings` flag, then managed. A plugin manifest's `defaultEnabled` (default true) applies when nothing is set. `CLAUDE_CODE_PLUGIN_DIRS` and `--plugin-dir` give `@inline` plugins.
- A project `.claude/plugins/` is not scanned.

**Detection.** `~/.claude` (or `$CLAUDE_CONFIG_DIR`), `~/.claude.json`, CLI `claude`. The Claude desktop app is `com.anthropic.claudefordesktop` (observed locally), but that app is not the CLI.

**Disable.** Verified (docs, settings reference).
- `disableBundledSkills: true`.
- `skillOverrides: { "<name>": "on" | "name-only" | "user-invocable-only" | "off" }`. This does not affect plugin skills.
- Permission deny rule `Skill` or `Skill(name)`.
- `syncClaudeAiSkills: false` and `syncClaudeAiPlugins: false`.
- `strictPluginOnlyCustomization` (managed, can target `skills`).
- Frontmatter `disable-model-invocation` and `user-invocable: false`.

**vercel-labs comparison.** Matches: `.claude/skills`, `$CLAUDE_CONFIG_DIR/skills`.

## 3. Cursor, now Grok Build (SpaceX)

**Renamed 2026-11-30.** Checked 2026-12-02: https://docs.grok.com/build/agents-window/skills lists two surfaces.

- The desktop app (the former Cursor) keeps `~/.cursor`, `~/.cursor/mcp.json` and Cursor's cube mark. Version 3.32.25, installed on 2026-12-02, is still `Cursor.app` with bundle `com.todesktop.230313mzl4w4u92`. Atlas also looks for `Grok Build.app`.
- The terminal app (`grok`) reads `~/.grok/skills` and `~/.agents/skills`. The docs say `~/.agents/skills` "is the only directory both surfaces read", so Atlas lists it as a separate agent. See section 21.
- Built-in skills: the docs name 17 for the desktop app. The local `~/.cursor/skills-cursor` folder has more.
- **Grok Bot** is a different product: cloud teammates whose skills live in an online library. Its docs (https://docs.grok.com/grok-bot/skills-routines-and-automations) name no folder on the Mac, so there is nothing for Atlas to read.

**Status: supported.** Verified (docs): https://cursor.com/docs/context/skills

- **Global:** `~/.cursor/skills`, `~/.agents/skills`. Also `~/.claude/skills` and `~/.codex/skills` (Cursor "loads skills from Claude and Codex directories"). Verified (docs).
- **Project:** `.cursor/skills`, `.agents/skills`, `.claude/skills`, `.codex/skills`. A `.cursor/skills` or `.agents/skills` folder "anywhere inside your repository is picked up", and nested ones apply only to files under that dir. Verified (docs).
- **Depth:** Cursor "walks the skills root recursively and picks up any SKILL.md it finds". Category folders are allowed, and no limit is documented. Parent dirs above the project root are not described. Verified (docs).
- **Built-in:** `~/.cursor/skills-cursor/` is scanned as "system" by T3 Code's Cursor provider (verified source: pingdotgg/t3code `packages/provider-cursor/src/server/skills.ts`). It is observed locally. Cursor's docs do not mention it.
  - Layout: observed locally on 2026-12-02 as `skills-cursor/<skill>/SKILL.md`, 27 skills, one level. Cursor manages the folder: `.cursor-managed-skills-manifest.json` lists `builtinSkillIds` and `managedSkillIds`, and `.sync-manifest.json` records `lastSyncedAt` per skill. A hidden `.kits/cursor-pages/canvas/` holds supporting material for `canvas`.
  - Atlas scans it at depth 1 as a built-in root for Cursor only, like Codex `.system`: copies are read-only, never synced to iCloud, and Cursor is their installer. Depth 1 and the hidden-folder rule keep `.kits` out.
- **Plugins:**
  - Plugins use `.cursor-plugin/plugin.json` (or an Agent Plugins root `plugin.json`) with `skills/<name>/SKILL.md`.
  - Local dev plugins go in `~/.cursor/plugins/local/<plugin>`.
  - Where marketplace plugins install, and how enabled state is stored, is not documented. Verified (docs: cursor.com/docs/plugins).
  - Repo skills are distributed through a marketplace (`.cursor-plugin/marketplace.json`).
- **Detection:** `~/.cursor`, `/Applications/Cursor.app`, bundle `com.todesktop.230313mzl4w4u92` (observed locally). CLI `cursor-agent` (unverified).
- **Disable:** frontmatter `disable-model-invocation: true` and `paths`. No global switch is documented. Cloud sync can be turned off in Settings → Agents.
- **vercel-labs comparison:** vercel has project `.agents/skills` and global `~/.cursor/skills`. This is consistent, but vercel doesn't mention the Claude/Codex/`~/.agents` reads.

## 4. Gemini CLI

**Status: supported.** `skills.enabled` defaults to true. Verified (docs): https://geminicli.com/docs/cli/skills/ and the `docs/reference/configuration.md` settings reference. Note: the docs banner says Gemini CLI was replaced by Antigravity CLI on 2026-06-18 for unpaid-tier and Google One users.

- **Tiers (lowest to highest precedence):** built-in, then extensions, then user (`~/.gemini/skills`, then `~/.agents/skills`, which wins within the tier), then workspace (`.gemini/skills`, then `.agents/skills`). Verified (docs, source: `packages/core/src/skills/skillManager.ts`).
- **Env:** `GEMINI_CLI_HOME` replaces `os.homedir()`. It moves `~/.gemini` and also the `~/.agents` lookup. Verified (source: `packages/core/src/utils/paths.ts`, `config/storage.ts`).
- **Project:** workspace root only (`targetDir`). Workspace skills are skipped when the folder is not trusted. No parent walk. Verified (source).
- **Depth:** glob `['SKILL.md', '*/SKILL.md']`, so either the root itself or direct children. It does not recurse, and it ignores `node_modules` and `.git`. Verified (source: `skillLoader.ts`).
- **Other agents:** does not read `.claude/skills`. Verified (source).
- **Extensions:** `~/.gemini/extensions/<ext>/skills/` (loaded with the same loader). Enablement overrides are stored in `~/.gemini/extensions/extension-enablement.json` as a per-path override list. Verified (source: `extension-manager.ts`, `extensionEnablement.ts`, `storage.ts`).
- **Detection:** `~/.gemini` (shared with Antigravity, so check `~/.gemini/settings.json` or the `gemini` binary). CLI `gemini`.
- **Disable:** `skills.enabled: false`, the `skills.disabled: [names]` list, `admin.skills.enabled: false`, and `/skills disable <name> [--scope workspace]`. Verified (docs).
- **vercel-labs comparison:** matches (`.agents/skills`, `~/.gemini/skills`).

## 5. OpenCode

**Status: supported.** Verified (docs): https://opencode.ai/docs/skills/

- **Global:** `~/.config/opencode/skills`, `~/.claude/skills`, `~/.agents/skills`. Verified (docs). An XDG override (`XDG_CONFIG_HOME`) is implied by vercel's use of xdg-basedir but is not stated in the docs (from vercel-labs/skills only).
- **Project:** `.opencode/skills`, `.claude/skills`, `.agents/skills`, searched "from the current directory up to the project root". Verified (docs).
- **Depth:** search stops 6 directories below the source root. A dir containing `SKILL.md` is one skill and is not searched further. Hidden dirs and `node_modules` are skipped. Plain `*.md` files at the source root are also accepted. Verified (docs).
- **Extra:** the `skills` array in `opencode.json` takes dirs or HTTP catalogs. Verified (docs).
- **Detection:** `~/.config/opencode`, CLI `opencode`.
- **Disable:** permission rules on the `skill` action (`deny` hides and rejects); frontmatter `disable-model-invocation` or `metadata.opencode/autoinvoke: false`. The current docs do not mention an env var like `OPENCODE_DISABLE_CLAUDE_CODE_SKILLS`.

## 6. GitHub Copilot

**Status: supported** across the CLI, VS Code (and Visual Studio and JetBrains agent mode), the cloud agent, and code review. Verified (docs): https://docs.github.com/en/copilot/concepts/agents/about-agent-skills

**Copilot CLI.** Verified (docs): cli-plugin-reference, add-skills, cli-config-dir-reference.
- Precedence (first found wins):
  1. `.github/skills`
  2. `.agents/skills`
  3. `.claude/skills`
  4. parent dirs' equivalents ("inherited", for monorepos)
  5. `~/.copilot/skills`
  6. `~/.agents/skills`
  7. plugin `skills/`
  8. `COPILOT_SKILLS_DIRS` env and config
- `COPILOT_HOME` overrides `~/.copilot`; `--config-dir` is deprecated. The search summary says `COPILOT_HOME` relocates skills. Devin's docs also state that Copilot global skills are read from `$COPILOT_HOME/skills`.
- Plugins: `~/.copilot/installed-plugins/<marketplace>/<plugin>/` or `.../_direct/<source-id>/`. Agent Plugins load only immediate `skills/<name>/SKILL.md`. Enable/disable is persisted to config, with an `enabledPlugins` key in managed or repo settings. The exact user key is not documented.
- Disable: `/skills` → Disable, `copilot skill disable <name>`.

**VS Code.** Verified (docs): https://code.visualstudio.com/docs/copilot/customization/agent-skills
- Locations by harness: Copilot uses `.github/skills` and `~/.copilot/skills`; the Claude harness uses `.claude/skills` and `~/.claude/skills`; the Codex harness uses `.agents/skills` and `~/.agents/skills`. Local sessions read all of them.
- `chat.agentSkillsLocations` is deprecated but still works. Extensions can contribute skills through `chatSkills` in `package.json`.
- Monorepo parent-discovery has separate requirements (linked, not stated).

**Cloud agent:** reads the repo's `.github/skills`, `.claude/skills`, and `.agents/skills`; personal skills come from `.copilot/skills` in a dotfiles repo. Verified (docs).

**Detection:** `~/.copilot` (CLI), CLI `copilot`, VS Code app.

**vercel-labs comparison:** vercel has project `.agents/skills` and global `~/.copilot/skills`. This is consistent.

## 7. Windsurf, now Devin Desktop (Cognition)

**Status: supported.** Windsurf was renamed Devin Desktop on 2026-06-02. Verified (docs): https://docs.devin.ai/desktop/cascade/skills (docs.windsurf.com redirects there), https://docs.devin.ai/desktop/devin-desktop-faq, https://docs.devin.ai/cli/extensibility/skills/overview, https://docs.devin.ai/cli/reference/configuration/read-config-from

- **Workspace:** `.devin/skills`, plus `.agents/skills` and the legacy `.windsurf/skills`. The Devin CLI also reads `.kiro/skills`, `.claude/skills/**/SKILL.md`, `.github/skills/**`, `.codex/skills/**`, and `.codeium/skills`. Verified (docs).
- **Global:** `~/.config/devin/skills`, `~/.agents/skills`, and `~/.codeium/<channel>/skills` (channel is `windsurf`, `windsurf-next`, or `windsurf-insiders`). Also `~/.copilot/skills` (or `$COPILOT_HOME/skills`), `~/.codex/skills` (always `~/.codex`, ignoring `CODEX_HOME`), and `~/.kiro/skills`. Verified (docs). `~/.codeium/windsurf/skills` is observed locally.
- **Nested:** rules in subdirectories are found lazily. For skills, the `**/SKILL.md` patterns on imported tool dirs suggest recursion. No depth limit is documented.
- **Plugins:** Devin plugins (`devin plugins`, `/<plugin>:<skill>`). The on-disk layout was not checked.
- **Detection:** `/Applications/Devin.app`, which keeps bundle id `com.exafunction.windsurf` (observed locally). Data dirs: `~/Library/Application Support/Devin/` (legacy `.../Windsurf/`), `~/.devin/extensions` (legacy `~/.windsurf/extensions`), `~/.codeium/windsurf/bin` (legacy `surf`/`windsurf` CLIs). Devin CLI binary `devin`. Verified (docs).
- **Disable:** imports from each tool can be turned off through `read_config_from` in `~/.config/devin/config.json`. Per-skill toggles weren't checked.
- **vercel-labs comparison:** vercel's `windsurf` entry (`.windsurf/skills`, `~/.codeium/windsurf/skills`) describes the legacy paths. It also has a separate `devin` entry (`.devin/skills`, `$XDG_CONFIG_HOME/devin/skills`). Both are still read.

## 8. Cline

**Status: supported.** Verified (docs): https://docs.cline.bot/features/skills

- **Docs:** project `.cline/skills` (recommended), `.clinerules/skills`, `.claude/skills`; global `~/.cline/skills`. Global wins over project on a name clash. Each skill has a UI toggle and is enabled by default.
- **Source:** `apps/vscode/src/core/storage/skill-directories.ts` scans project `.clinerules/skills`, `.cline/skills`, `.claude/skills`, `.agents/skills` (cwd only), and global `~/.cline/skills` and `~/.agents/skills`. Verified (source). **The docs leave out `.agents/skills`, but the source reads it.**
- **Plugins:** the SDK treats `.agents/plugins` (Agent Plugins, `plugin.json`) and `.cline/plugins` (JS/TS modules) as plugin roots. Verified (source: `sdk/packages/shared/src/storage/paths.ts`).
- **Detection:** `~/.cline` (vercel). VS Code extension id `saoudrizwan.claude-dev` (unverified).
- **Toggle storage:** not documented. Probably extension global/workspace state (unverified).
- **vercel-labs comparison:** vercel installs to `.agents/skills` and `~/.agents/skills`. The source supports this; the docs don't.

## 9. Roo Code

**Status: supported.** Verified (docs): https://roocodeinc.github.io/Roo-Code/features/skills (moved from docs.roocode.com).
- **Locations:**
  - Global: `~/.roo/skills`, `~/.agents/skills`.
  - Project: `.roo/skills`, `.agents/skills`.
  - Mode-specific `skills-{mode}` variants of each, e.g. `.roo/skills-architect`.
- **Precedence:** project `.roo` mode-specific, then project `.roo` generic, then project `.agents` mode-specific, then project `.agents` generic, then the same order for global.
- **Symlinks:** supported. The name comes from the symlink, and frontmatter `name` must match it.
- `.claude/skills` is not mentioned.
- **Disable:** not documented.
- **vercel-labs comparison:** vercel has `.roo/skills` and `~/.roo/skills`. This is consistent, but vercel misses `.agents`.

## 10. Continue

**Status: supported in source.** I found no official published docs page: docs.continue.dev skills URL returns 404, and a `docs-agent-skills` draft branch exists.
- **IDE core** (`core/config/markdown/loadMarkdownSkills.ts`): `.continue/skills` in workspace dirs and global `~/.continue/skills` (via `getAllDotContinueDefinitionFiles`), plus `<workspace>/.claude/skills`. It walks dirs recursively and keeps files named `SKILL.md`. Verified (source).
- **`cn` CLI** (`extensions/cli/src/util/loadMarkdownSkills.ts`): `<cwd>/.continue/skills`, `<cwd>/.claude/skills`, `$continueHome/skills`. Verified (source). Global dir override `CONTINUE_GLOBAL_DIR` (source reference in `extensions/cli/src/env.ts`; the exact semantics are unverified).
- Does not read `.agents/skills`. Verified (source).
- **Detection:** `~/.continue`, CLI `cn`.
- **vercel-labs comparison:** matches (`.continue/skills`, `~/.continue/skills`).

## 11. Amp (Sourcegraph / ampcode)

**Status: supported.** Verified (docs): https://ampcode.com/docs/customize/skills
- **Precedence (first by name wins):**
  1. `~/.config/agents/skills`
  2. `~/.agents/skills`
  3. `~/.config/amp/skills`
  4. `.agents/skills` in the project and searched parent dirs
  5. `.claude/skills` in those dirs
  6. `~/.claude/skills`
  7. `~/.claude/plugins/cache/`
  8. `amp.skills.path` dirs
  9. the personal skills repo
  10. the workspace skills repo
  11. official Amp skills
- **Depth:** recursive, up to 5 directories below each skills root.
- **Plugins:** `.amp/plugins/` (project), `$XDG_CONFIG_HOME/amp/plugins/` or `~/.config/amp/plugins/` (global). A plugin can register a bundled skill as `<plugin>:<skill>`. Personal and workspace skills are hosted Git repos, not on local disk. Verified (docs: /docs/customize/plugins).
- **Disable:** `amp.skills.disableClaudeCodeSkills` and `amp.skills.disableGlobalAgentsSkills`. Verified (docs). The settings file is presumably `~/.config/amp/settings.json` (unverified).
- **Detection:** `~/.config/amp` (vercel), CLI `amp`.
- **vercel-labs comparison:** vercel's global is `$XDG_CONFIG_HOME/agents/skills`, which matches the top entry.

## 12. Kiro (AWS)

**Status: supported in IDE and CLI.** Verified (docs): https://kiro.dev/docs/skills/
- Workspace `.kiro/skills`; global `~/.kiro/skills` (IDE and CLI only). Workspace wins on a name clash.
- `.agents/skills` and `.claude/skills` are not documented.
- Custom agents load skills only through `skill://` URIs in `resources`.
- "Powers" bundle MCP tools with knowledge.
- **Disable:** not documented.
- **Detection:** `~/.kiro` (observed locally), `Kiro.app`, CLI `kiro-cli` (vercel's agent name; binary unverified).
- **vercel-labs comparison:** matches.

## 13. Factory Droid

**Status: supported.** Verified (docs): https://docs.factory.com/cli/configuration/skills (docs.factory.ai redirects there).
- **Locations:**
  - Project: `<repo>/.factory/skills`.
  - Folder-specific `<repo>/<area>/.factory/skills`, loaded after Droid inspects that area.
  - Personal: `~/.factory/skills`.
  - Compatibility: `<repo>/.agents/skills/**`, `<repo>/.agent/skills/**`, `~/.agents/skills/**`, `~/.agent/skills/**`.
  - Mission dirs, automation dirs (`~/.factory/automations/<a>/skills`), and plugin `skills/`.
- **Claude:** there is an "Import from Claude" tab. `.claude/skills` is not listed as auto-read.
- **Plugins:** `.factory-plugin/plugin.json` (Claude Code `.claude-plugin/` layouts are translated on cache copy). Enabled state is in the `enabledPlugins` setting. The cache path is not documented. Verified (docs: /cli/configuration/plugins).
- **Disable:** `disabledSkills: [...]` in `~/.factory/settings.json` or `<project>/.factory/settings.json` (merged); frontmatter `enabled: false` and `disable-model-invocation`. Verified (docs).
- **Detection:** `~/.factory`, CLI `droid`.
- **vercel-labs comparison:** matches the vercel comment that Droid reads `.agents/skills` and `~/.agents/skills`.

## 14. Goose (now under aaif-goose)

**Status: supported** through the built-in Skills platform extension, enabled by default. Verified (docs): goose docs `guides/context-engineering/using-skills`. Verified (source): `aaif-goose/goose/crates/goose/src/skills/mod.rs`, `config/paths.rs`.
- **Project (working dir only):** `.agents/skills`, `.goose/skills`, `.claude/skills`.
- **Global:** `~/.agents/skills`, `<config_dir>/skills`, `~/.claude/skills`, `~/.config/agents/skills`.
  - `<config_dir>` comes from etcetera `choose_app_strategy`, which is XDG on macOS, so `~/.config/goose/skills` or `$XDG_CONFIG_HOME/goose/skills`.
  - `GOOSE_PATH_ROOT` relocates config to `<root>/config`.
- **Plugins:** `~/.agents/plugins/<plugin>/skills/` (user), plus project-scope plugins. Only enabled plugins contribute.
- **Detection:** `~/.config/goose`, `Goose.app` (unverified), CLI `goose`.
- **vercel-labs comparison:** vercel has `.goose/skills` and `$XDG_CONFIG_HOME/goose/skills`. Both are still read, but goose now prefers `.agents/skills`.

## 15. Trae (ByteDance)

**Status: supported.** Verified (docs): https://docs.trae.ai/ide/skills (JS-rendered; read from the page's embedded content).
- Project `.trae/skills/`; global `~/.trae/skills` (`%userprofile%/.trae/skills` on Windows). Built-in skills exist.
- `.agents/skills` and `.claude/skills` are not documented.
- **Detection:** `~/.trae` (and `~/.trae-cn` for the CN build, from vercel-labs/skills only), `Trae.app` (unverified).
- **vercel-labs comparison:** matches.

## 16. Qwen Code

**Status: supported.** Verified (docs): https://qwenlm.github.io/qwen-code-docs/en/users/features/skills/
- Personal: `~/.qwen/skills`, `~/.agents/skills` (`.qwen` wins on a clash). Project: `.qwen/skills`, `.agents/skills`.
- Extension skills come from an extension's `skills/` dir, declared in `qwen-extension.json`.
- **Disable:** `skills.disabled`, `skills.defaultDisabled`, `skills.enabled` (extension skills use `ext:name`); the `/skills` panel; frontmatter `user-invocable` and `disable-model-invocation`.
- **Detection:** `~/.qwen`, CLI `qwen`.
- **vercel-labs comparison:** vercel has `.qwen/skills` and `~/.qwen/skills`, which is consistent but misses `.agents`.

## 17. Augment Code (Auggie CLI)

**Status: supported.** Verified (docs): https://docs.augmentcode.com/cli/skills
- **Precedence:**
  1. `~/.augment/skills`
  2. `<workspace>/.augment/skills`
  3. `~/.claude/skills`
  4. `~/.agents/skills`
  5. `.augment/skills`, `.claude/skills`, `.agents/skills` in cwd and parents up to the git root
- **Extra:** the `--skill <path>` flag and the `skills` array in `settings.json`.
- **Disable:** the `--no-skills` flag and `enableSkillCommands: false`.
- **Plugins:** not documented.
- **Detection:** `~/.augment`, CLI `auggie`.

## 18. Google Antigravity

**Status: supported in the App, IDE, and CLI.** Verified (docs): https://antigravity.google/docs/skills
- **Workspace:** `.agents/skills`. The App also reads parent folders up to the repo root. The legacy `.agent/skills` is still supported.
- **Global:** `~/.gemini/config/skills` (all three).
  - The CLI also reads `~/.gemini/antigravity-cli/skills` and `~/.gemini/skills`, and plugin skills at `~/.gemini/config/plugins/<plugin>/skills/`.
  - The IDE also reads the legacy `~/.gemini/antigravity/skills`.
- **Global `~/.agents/skills`: not read.** vercel says "none of them reads ~/.agents/skills outside a workspace". T3 Code's source says the same: "~/.agents/skills is ignored because .agents/skills is project-only".
- **Env:** T3 Code's source refers to a `GEMINI_HOME` override (unverified against Google's docs).
- **Detection:** `~/.gemini/antigravity` (observed locally) and `~/.gemini/antigravity-cli` (vercel), `Antigravity.app` (unverified), CLI `agy` (vercel comment).
- **Disable:** not documented. There is a Customizations menu.

## 19. Pi (badlogic/pi-mono coding agent)

**Status: supported.** Verified (docs in source repo): `packages/coding-agent/docs/skills.md`, `configuration.md`, `settings.md`, `packages.md`.
- **Global:** `<agent-dir>/skills`, where `<agent-dir>` is `~/.pi/agent` (override with `PI_CODING_AGENT_DIR`), plus `~/.agents/skills`.
- **Project:** `.pi/skills` (after project trust is granted) and `.agents/skills` from cwd through ancestors, stopping at the repo root.
- **Depth:** directories with `SKILL.md` are discovered recursively. Some standalone `.md` skills are accepted. On a name collision the first one found wins.
- **Extra:** the `skills: string[]` setting; Pi packages (npm/git) declared in `~/.pi/agent/settings.json` or `.pi/settings.json` under `packages`.
- `.claude/skills` is not mentioned.
- **Disable:** `enableSkillCommands` (commands only) and frontmatter `disable-model-invocation`.
- **Detection:** `~/.pi/agent`, CLI `pi`.
- **vercel-labs comparison:** matches.

## 20. OpenHands

**Status: supported.** Verified (docs): https://docs.openhands.dev/overview/skills. Verified (source): `OpenHands/software-agent-sdk/openhands-sdk/openhands/sdk/skills/skill.py`.
- **User:** `~/.agents/skills`, then `~/.openhands/skills`, then `~/.openhands/microagents` (legacy). Installed skills go in `~/.openhands/skills/installed/`; a cache in `~/.openhands/skills-cache/`.
- **Project:** `.agents/skills`, then `.openhands/skills`, then `.openhands/microagents`. Within each, the first one found wins.
- `.claude/skills` is not read (`CLAUDE.md` is read as context).
- **Disable:** Agent Canvas → Customize → Skills (allow-list and deny-list).
- **Detection:** `~/.openhands`, CLI `openhands` (unverified).
- **vercel-labs comparison:** vercel has `.openhands/skills` and `~/.openhands/skills`, which are legacy but still read.

## 21. Other agents with documented skills support

- **Zed:** `~/.agents/skills` and `<worktree>/.agents/skills` (trusted worktrees only); project overrides global. Verified (docs): https://zed.dev/docs/ai/skills
- **Grok Build CLI:** verified (source: `xai-org/grok-build`, pushed 2026-09-29; docs: `user-guide/08-skills.md`).
  - Global: `$GROK_HOME/skills` or `~/.grok/skills`, `~/.agents/skills`, `~/.claude/skills`, `~/.cursor/skills`. The last two can be turned off in `config.toml`; Atlas assumes the default, on.
  - Project: `.grok`, `.agents`, `.claude` and `.cursor` skills in every folder from the working folder to the repository root.
  - Depth: 6 (`MAX_SKILL_WALK_DEPTH` is 5, counted from 0). Bundled skills: `$GROK_HOME/bundled/skills`. It doesn't read `~/.cursor/skills-cursor`.
  - It also drops skills by name: 14 of Cursor's built-in names under any `.cursor` folder, and `pdf`, `docx`, `xlsx`, `pptx` and `skill-creator` under `.claude`. Atlas doesn't model this.
- **OpenClaw:** `$OPENCLAW_STATE_DIR/skills` or `~/.openclaw/skills`, and `~/.agents/skills`, 6 levels. Project: `.agents/skills`. Its workspace `skills` folder is left out, because any project can have a folder by that name. Verified (docs): https://docs.openclaw.ai/tools/skills. App bundle `ai.openclaw.mac` (Homebrew cask).
- **Warp:** `~/.agents/skills`, `~/.warp/skills` and the same nine vendor folders in the home folder and in projects up to the Git root. Verified (docs): https://docs.warp.dev/agents/capabilities/skills/. Bundle `dev.warp.Warp-Stable` (Homebrew cask).
- **Crush:** `$XDG_CONFIG_HOME/crush/skills`, `$XDG_CONFIG_HOME/agents/skills`, `~/.agents/skills`, `~/.claude/skills`; project `.agents`, `.crush`, `.claude` and `.cursor` skills. `CRUSH_SKILLS_DIR` isn't followed. Verified (README).
- **Kilo Code:** `~/.kilo/skills`, `~/.agents/skills`; project `.kilo/skills`, `.agents/skills`. `.claude/skills` only with a setting on, so it's left out. Verified (docs): https://kilo.ai/docs/customize/skills
- **Junie:** `~/.junie/skills`, `~/.agents/skills`; project `.junie/skills`, `.agents/skills`. Verified (docs): https://junie.jetbrains.com/docs/agent-skills.html
- **Not added:** Hermes Agent copies its bundled skills into `~/.hermes/skills`, so they would all look like the person's own. Kimi CLI's repository is archived. Mistral Vibe and Qoder are smaller; a custom agent in Settings covers them.
- Roo Code's repository has been archived since May 2026. Atlas keeps it for the folders people still have.
- **From vercel-labs/skills only (unchecked):**

| Agent | Project dir | Global dir |
|---|---|---|
| Mistral Vibe | `.vibe/skills` | `$VIBE_HOME/skills` |
| Kimi Code CLI | `.agents/skills` | `~/.agents/skills` |
| Qoder | `.qoder/skills` | `~/.qoder/skills` |
| CodeBuddy | `.codebuddy/skills` | `~/.codebuddy/skills` |
| Rovo Dev | `.rovodev/skills` | `~/.rovodev/skills` |
| Tabnine CLI | `.tabnine/agent/skills` | `~/.tabnine/agent/skills` |
| Hermes Agent | `.hermes/skills` | `$HERMES_HOME/skills` |
| Replit | `.agents/skills` | n/a |

  vercel-labs lists about 75 agents in total.
- **vercel-labs legacy project dirs** it still scans when discovering skills in repos: `.cline/skills`, `.codex/skills`, `.factory/skills`, `.github/skills`, `.kilo/skills`, `.kilocode/skills`, `.opencode/skills`, `.pi/skills`.

## 22. T3 Code (t3.codes / pingdotgg/t3code)

- An orchestration GUI ("The best way to control Claude Code, Codex and more from any computer or phone") that runs the underlying agent CLIs as providers.
- **No skills directory of its own.** The repo's own `.claude/skills` is for developing T3 Code itself. At runtime each provider driver scans that agent's native locations and lists them in T3's slash menu. Verified (source):
  - `packages/provider-cursor/src/server/skills.ts` scans `.cursor/skills`, `.agents/skills`, `.codex/skills`, `.claude/skills` under cwd and home, plus `~/.cursor/skills-cursor` (system), with a depth limit.
  - `apps/server/src/provider/Drivers/ClaudeSkills.ts` reads Claude settings layers (managed, user, project, local) for `enabledPlugins` and `syncClaudeAiPlugins`.
  - `apps/server/src/provider/Drivers/AntigravitySkills.ts` scans `<GEMINI_HOME>/config/skills` and `<GEMINI_HOME>/antigravity-cli/skills`.
  - There are also `provider-grok` and `provider-fx` skill scanners.
- **Detection:** `/Applications/T3 Code (Beta).app`, bundle `com.t3tools.t3code` (observed locally); `~/.t3` (contains `bin`, `caches`, `userdata`, `worktrees`; no `skills`) (observed locally).
- **Implication for Skills Atlas:** do not treat T3 Code as a skill consumer. Optionally show it as a "host" that surfaces the other agents' skills.

---

## Places where vercel-labs/skills and the vendors disagree

1. **Cline:** the docs omit `.agents/skills` and `~/.agents/skills`; the source and vercel include them.
2. **Windsurf / Devin:** vercel's `windsurf` entry gives only the legacy paths. Current docs put `.devin/skills`, `~/.config/devin/skills`, and `.agents/skills` first.
3. **Goose:** vercel gives `.goose/skills` and `~/.config/goose/skills`. Goose's current canonical writable dirs are `.agents/skills` and `~/.agents/skills`; its plugins are in `~/.agents/plugins`.
4. **OpenHands:** vercel gives `.openhands/skills`. Current docs prefer `.agents/skills` and `~/.agents/skills`.
5. **Codex:** vercel omits `$CODEX_HOME/skills` (deprecated but read), `.codex/skills` (project config layer), and `/etc/codex/skills`.
6. **Cursor:** vercel's global is `~/.cursor/skills` only. Cursor also reads `~/.agents/skills`, `~/.claude/skills`, and `~/.codex/skills`.
7. **Roo, Qwen:** vercel uses the agent-specific dirs only. Both also read `.agents/skills` and `~/.agents/skills`.
8. **Antigravity:** consistent. vercel explicitly marks that global `~/.agents/skills` is not read.

## Practical guidance for scan depth (for the Swift app)

| Agent | How deep it scans each skills root |
|---|---|
| Gemini CLI | Direct children only (`*/SKILL.md`) |
| Claude Code | `<name>/SKILL.md` (no recursion documented) |
| Copilot plugins | Immediate subdirs |
| Codex | Recursive to 6 levels, skips hidden dirs |
| OpenCode | 6 levels |
| Amp | 5 levels |
| Cursor, Pi, Devin (`**/SKILL.md`) | Recursive, no limit documented |

A conservative scanner should recurse up to 6 levels, skip hidden dirs, `node_modules`, and `.git`, stop descending once it finds a `SKILL.md`, and follow symlinks. Then attribute each skill to the agents whose documented roots and depth rules include it.
