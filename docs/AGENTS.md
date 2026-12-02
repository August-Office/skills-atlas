# Supported agents

Skills Atlas reads the skill folders of the agents below. The table is generated from
`AgentRegistry` in `Sources/AtlasCore/AgentRegistry.swift`, so it always matches what the app does.
Don't edit it by hand: change the registry and run

```sh
ATLAS_WRITE_AGENT_DOCS=1 ./scripts/test.sh --filter AgentMatrix
```

CI regenerates the table and fails if it differs from the committed file.

**Support levels**

- **verified**: the vendor documents the folders, and the definition was checked against their docs or source.
- **experimental**: supported in the agent's source but undocumented, or only partly documented. Expect changes.

**Reading the table**

- *Personal folders* are read for every project. `$VAR/path or ~/fallback/path` means Atlas follows the
  environment variable when it holds an absolute path.
- *Project folders* are relative to the project you open with **Choose Project…**.
- "N levels" means the agent finds `SKILL.md` up to N folders below the root. Without a note, only
  `<name>/SKILL.md` counts. "root `SKILL.md`" means a manifest directly in the root counts too.
- "parent folders" means the agent also reads the same folder in each parent of the working folder, up to
  the repository root. Atlas records this but doesn't scan parent folders yet.
- *Atlas installs to* shows the personal folder first, then the project folder.

Sources for each definition are collected in [research/agent-directories.md](research/agent-directories.md).
**Agent states.** The sidebar shows each agent's state. *Configured*: Atlas found the agent (a config
folder, an app by bundle ID, or its command on the search path) and its install folder exists. *Installed*:
found, with no skills folder yet. *Supported*: Atlas reads its folders, but the agent wasn't found, so it
appears only under More Agents in Settings. *Not Detected*: a custom agent whose folders don't exist.

Custom agents and skill folders are added in Settings with Add Folder. Choose which agent reads the folder or
call it a custom agent. They are stored in `~/Library/Application Support/Skills Atlas/agents.json`
and aren't listed here. If the file is damaged, Atlas reports it and leaves it alone until you fix or move it.

<!-- BEGIN GENERATED AGENT TABLE: run `ATLAS_WRITE_AGENT_DOCS=1 ./scripts/test.sh --filter AgentMatrix` -->
| Agent | Support | Personal folders | Project folders | Atlas installs to | Docs |
|---|---|---|---|---|---|
| Codex | verified | `~/.agents/skills` (6 levels)<br>`$CODEX_HOME/skills` or `~/.codex/skills` (6 levels)<br>`$CODEX_HOME/skills/.system` or `~/.codex/skills/.system` (built-in) | `.agents/skills` (6 levels, parent folders)<br>`.codex/skills` (6 levels) | `~/.agents/skills`<br>`.agents/skills` | [docs](https://learn.chatgpt.com/docs/build-skills) |
| Claude Code | verified | `$CLAUDE_CONFIG_DIR/skills` or `~/.claude/skills`<br>`$CLAUDE_CONFIG_DIR/skills/synced` or `~/.claude/skills/synced` (2 levels, account-synced) | `.claude/skills` (parent folders) | `$CLAUDE_CONFIG_DIR/skills` or `~/.claude/skills`<br>`.claude/skills` | [docs](https://code.claude.com/docs/en/skills) |
| Grok Build | verified | `~/.cursor/skills` (8 levels)<br>`~/.agents/skills` (8 levels)<br>`$CLAUDE_CONFIG_DIR/skills` or `~/.claude/skills` (8 levels)<br>`$CODEX_HOME/skills` or `~/.codex/skills` (8 levels)<br>`~/.cursor/skills-cursor` (built-in) | `.cursor/skills` (8 levels)<br>`.agents/skills` (8 levels)<br>`.claude/skills` (8 levels)<br>`.codex/skills` (8 levels) | `~/.cursor/skills`<br>`.cursor/skills` | [docs](https://docs.grok.com/build/agents-window/skills) |
| Gemini CLI | verified | `$GEMINI_CLI_HOME/.gemini/skills` or `~/.gemini/skills` (root `SKILL.md`)<br>`~/.agents/skills` (root `SKILL.md`) | `.gemini/skills` (root `SKILL.md`)<br>`.agents/skills` (root `SKILL.md`) | `$GEMINI_CLI_HOME/.gemini/skills` or `~/.gemini/skills`<br>`.gemini/skills` | [docs](https://geminicli.com/docs/cli/skills/) |
| OpenCode | verified | `$XDG_CONFIG_HOME/opencode/skills` or `~/.config/opencode/skills` (6 levels)<br>`$CLAUDE_CONFIG_DIR/skills` or `~/.claude/skills` (6 levels)<br>`~/.agents/skills` (6 levels) | `.opencode/skills` (6 levels, parent folders)<br>`.claude/skills` (6 levels, parent folders)<br>`.agents/skills` (6 levels, parent folders) | `$XDG_CONFIG_HOME/opencode/skills` or `~/.config/opencode/skills`<br>`.opencode/skills` | [docs](https://opencode.ai/docs/skills/) |
| GitHub Copilot | verified | `$COPILOT_HOME/skills` or `~/.copilot/skills`<br>`~/.agents/skills`<br>`~/.claude/skills` | `.github/skills` (parent folders)<br>`.agents/skills` (parent folders)<br>`.claude/skills` (parent folders) | `$COPILOT_HOME/skills` or `~/.copilot/skills`<br>`.github/skills` | [docs](https://docs.github.com/en/copilot/concepts/agents/about-agent-skills) |
| Devin | verified | `~/.config/devin/skills` (8 levels)<br>`~/.agents/skills` (8 levels)<br>`~/.codeium/windsurf/skills` (8 levels) | `.devin/skills` (8 levels)<br>`.agents/skills` (8 levels)<br>`.windsurf/skills` (8 levels) | `~/.config/devin/skills`<br>`.devin/skills` | [docs](https://docs.devin.ai) |
| Cline | experimental | `~/.cline/skills`<br>`~/.agents/skills` | `.clinerules/skills`<br>`.cline/skills`<br>`.claude/skills`<br>`.agents/skills` | `~/.cline/skills`<br>`.cline/skills` | [docs](https://docs.cline.bot/features/skills) |
| Roo Code | verified | `~/.roo/skills`<br>`~/.agents/skills` | `.roo/skills`<br>`.agents/skills` | `~/.roo/skills`<br>`.roo/skills` | [docs](https://roocodeinc.github.io/Roo-Code/features/skills) |
| Continue | experimental | `$CONTINUE_GLOBAL_DIR/skills` or `~/.continue/skills` | `.continue/skills`<br>`.claude/skills` | `$CONTINUE_GLOBAL_DIR/skills` or `~/.continue/skills`<br>`.continue/skills` | – |
| Amp | verified | `~/.config/agents/skills` (5 levels)<br>`~/.agents/skills` (5 levels)<br>`~/.config/amp/skills` (5 levels)<br>`~/.claude/skills` (5 levels) | `.agents/skills` (5 levels, parent folders)<br>`.claude/skills` (5 levels, parent folders) | `~/.config/amp/skills`<br>`.agents/skills` | [docs](https://ampcode.com/docs/customize/skills) |
| Kiro | verified | `~/.kiro/skills` | `.kiro/skills` | `~/.kiro/skills`<br>`.kiro/skills` | [docs](https://kiro.dev/docs/skills/) |
| Factory Droid | verified | `~/.factory/skills`<br>`~/.agents/skills`<br>`~/.agent/skills` | `.factory/skills`<br>`.agents/skills`<br>`.agent/skills` | `~/.factory/skills`<br>`.factory/skills` | [docs](https://docs.factory.ai/cli/configuration/skills) |
| Goose | verified | `~/.agents/skills`<br>`~/.config/goose/skills`<br>`~/.claude/skills`<br>`~/.config/agents/skills` | `.agents/skills`<br>`.goose/skills`<br>`.claude/skills` | `~/.config/goose/skills`<br>`.goose/skills` | – |
| Trae | verified | `~/.trae/skills` | `.trae/skills` | `~/.trae/skills`<br>`.trae/skills` | [docs](https://docs.trae.ai/ide/skills) |
| Qwen Code | verified | `~/.qwen/skills`<br>`~/.agents/skills` | `.qwen/skills`<br>`.agents/skills` | `~/.qwen/skills`<br>`.qwen/skills` | [docs](https://qwenlm.github.io/qwen-code-docs/en/users/features/skills/) |
| Augment | verified | `~/.augment/skills`<br>`~/.claude/skills`<br>`~/.agents/skills` | `.augment/skills` (parent folders)<br>`.claude/skills` (parent folders)<br>`.agents/skills` (parent folders) | `~/.augment/skills`<br>`.augment/skills` | [docs](https://docs.augmentcode.com/cli/skills) |
| Antigravity | verified | `~/.gemini/config/skills`<br>`~/.gemini/antigravity-cli/skills`<br>`~/.gemini/skills`<br>`~/.gemini/antigravity/skills` | `.agents/skills` (parent folders)<br>`.agent/skills` | `~/.gemini/config/skills`<br>`.agents/skills` | [docs](https://antigravity.google/docs/skills) |
| Pi | verified | `$PI_CODING_AGENT_DIR/skills` or `~/.pi/agent/skills` (8 levels)<br>`~/.agents/skills` (8 levels) | `.pi/skills` (8 levels)<br>`.agents/skills` (8 levels, parent folders) | `$PI_CODING_AGENT_DIR/skills` or `~/.pi/agent/skills`<br>`.pi/skills` | – |
| OpenHands | verified | `~/.agents/skills`<br>`~/.openhands/skills` | `.agents/skills`<br>`.openhands/skills` | `~/.openhands/skills`<br>`.openhands/skills` | [docs](https://docs.openhands.dev/overview/skills) |
| Zed | verified | `~/.agents/skills` | `.agents/skills` | `~/.agents/skills`<br>`.agents/skills` | [docs](https://zed.dev/docs/ai/skills) |
| Grok Build CLI | verified | `$GROK_HOME/skills` or `~/.grok/skills` (6 levels)<br>`~/.agents/skills` (6 levels)<br>`~/.claude/skills` (6 levels)<br>`~/.cursor/skills` (6 levels)<br>`$GROK_HOME/bundled/skills` or `~/.grok/bundled/skills` (6 levels, built-in) | `.grok/skills` (6 levels, parent folders)<br>`.agents/skills` (6 levels, parent folders)<br>`.claude/skills` (6 levels, parent folders)<br>`.cursor/skills` (6 levels, parent folders) | `$GROK_HOME/skills` or `~/.grok/skills`<br>`.grok/skills` | [docs](https://docs.grok.com/build/agents-window/skills) |
| OpenClaw | verified | `$OPENCLAW_STATE_DIR/skills` or `~/.openclaw/skills` (6 levels)<br>`~/.agents/skills` (6 levels) | `.agents/skills` (6 levels) | `$OPENCLAW_STATE_DIR/skills` or `~/.openclaw/skills`<br>`.agents/skills` | [docs](https://docs.openclaw.ai/tools/skills) |
| Warp | verified | `~/.agents/skills`<br>`~/.warp/skills`<br>`~/.claude/skills`<br>`~/.codex/skills`<br>`~/.cursor/skills`<br>`~/.gemini/skills`<br>`~/.copilot/skills`<br>`~/.factory/skills`<br>`~/.github/skills`<br>`~/.opencode/skills` | `.agents/skills` (parent folders)<br>`.warp/skills` (parent folders)<br>`.claude/skills` (parent folders)<br>`.codex/skills` (parent folders)<br>`.cursor/skills` (parent folders)<br>`.gemini/skills` (parent folders)<br>`.copilot/skills` (parent folders)<br>`.factory/skills` (parent folders)<br>`.github/skills` (parent folders)<br>`.opencode/skills` (parent folders) | `~/.warp/skills`<br>`.warp/skills` | [docs](https://docs.warp.dev/agents/capabilities/skills/) |
| Crush | verified | `$XDG_CONFIG_HOME/crush/skills` or `~/.config/crush/skills`<br>`$XDG_CONFIG_HOME/agents/skills` or `~/.config/agents/skills`<br>`~/.agents/skills`<br>`~/.claude/skills` | `.agents/skills`<br>`.crush/skills`<br>`.claude/skills`<br>`.cursor/skills` | `$XDG_CONFIG_HOME/crush/skills` or `~/.config/crush/skills`<br>`.crush/skills` | [docs](https://github.com/charmbracelet/crush#agent-skills) |
| Kilo Code | verified | `~/.kilo/skills`<br>`~/.agents/skills` | `.kilo/skills`<br>`.agents/skills` | `~/.kilo/skills`<br>`.kilo/skills` | [docs](https://kilo.ai/docs/customize/skills) |
| Junie | verified | `~/.junie/skills`<br>`~/.agents/skills` | `.junie/skills`<br>`.agents/skills` | `~/.junie/skills`<br>`.junie/skills` | [docs](https://junie.jetbrains.com/docs/agent-skills.html) |
<!-- END GENERATED AGENT TABLE -->
