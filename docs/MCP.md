# Connect agents to Atlas (MCP)

Skills Atlas includes a [Model Context Protocol](https://modelcontextprotocol.io) server, `atlas mcp`.
An agent connected to it can ask Atlas about the skills on your Mac, across all 27 agents and the current
project, without reading folders itself.

The server only reads. It has no tools that install, update or remove a skill; those stay in the app,
behind a review you see. It makes no network requests.

## Connect an agent

Open **Skills Atlas → Settings → MCP**. Each agent Atlas can configure has a **Connect** button:

| Agent | File Atlas changes |
|---|---|
| Claude Code | `~/.claude.json` (`mcpServers`, user scope), or `$CLAUDE_CONFIG_DIR/.claude.json` |
| Codex | `~/.codex/config.toml` (`[mcp_servers.skills-atlas]`), or `$CODEX_HOME/config.toml` |
| Grok Build | `~/.cursor/mcp.json` |
| Gemini CLI | `~/.gemini/settings.json` |
| Devin | `~/.config/devin/mcp_config.json`, or `$XDG_CONFIG_HOME/devin/mcp_config.json` |

Before anything changes, Atlas shows the exact entry it will add. It adds or replaces one entry named
`skills-atlas`, leaves every other setting alone, and saves a copy of the file in
`~/Library/Application Support/Skills Atlas/Backups/MCP` first (the last five per agent). It writes
through a symbolic link to the real file and keeps the file's permissions. A JSON file with comments
can't be rewritten exactly, so Atlas leaves it alone and says so. JSON files are written back with
two-space indentation.

**Disconnect** removes only that entry. Restart the agent after either change.

Claude Code saves `~/.claude.json` while it runs and can write over the new entry. When Claude Code
(or another agent) is running, the preview says so: quit it first. While the MCP tab is open, Atlas
rereads the settings files every two seconds; if an entry it added is gone, the row says **Removed by
Claude Code** and offers **Reconnect**.

A Finder-opened app doesn't see variables your shell sets, so the first time the MCP tab opens, Atlas
runs your login shell once (only one listed in `/etc/shells`, with no input, a minimal environment and
a three-second limit) and reads `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GEMINI_CLI_HOME` and `XDG_CONFIG_HOME`. It keeps only
absolute paths to folders that exist, and uses them to find each agent's settings file. The row's tooltip
says when a location came from your shell. Library scanning doesn't use these values yet.

If you move the app, the entry still points at the old location and the row says **Points elsewhere**.
Choose **Reconnect**. Move Skills Atlas to Applications before connecting: an app opened from a disk
image runs from a temporary path.

For other agents, such as OpenCode or VS Code, choose **Copy Configuration** and paste the entry into
the agent's MCP settings as a stdio server:

```json
{
  "mcpServers": {
    "skills-atlas": {
      "command": "/Applications/Skills Atlas.app/Contents/MacOS/atlas",
      "args": ["mcp"]
    }
  }
}
```

## Tools

| Tool | What it returns |
|---|---|
| `list_skills` | Skills with description, agents that can read them, scope, source, number of copies and whether copies differ. Filter by `query` or `agent`. |
| `get_skill` | One skill: its `SKILL.md` instructions, metadata, file list, and every copy with folder, agents, availability, fingerprint and local edits. |
| `read_skill_file` | A text file from a skill's package, up to 256 KB. Only paths in the package's file list; links and special files are refused. |
| `review_skill` | Atlas's security and format checks on an installed skill, or on any folder with a `SKILL.md`, such as one the agent is about to install. |
| `library_health` | Library health findings at or above `min_severity` (default `warning`). |
| `list_agents` | The agents Atlas knows, whether each is installed, and its personal skills folder. |

Every tool takes an optional `project`, an absolute folder to include. By default the server includes
the folder the agent started it in, unless that is your home folder or one of its parents.

Text that comes from a skill is returned in fields named `untrusted…`, and the server's instructions
tell the agent not to follow it unless you asked to use that skill, and to read skill files only when the
task needs them. Treat review results the way the app does: a clean review means only that no known
pattern matched.

## Limits on what agents can read

Some agents approve read-only tools without asking you, so a prompt injection could try to collect
skill contents. The server limits that:

- **Secrets are redacted** in everything that comes from a skill: instructions, file contents, finding
  evidence, and frontmatter. AWS access keys, GitHub tokens, Anthropic and OpenAI keys, Slack tokens,
  Google API keys, Stripe live keys, PEM private keys and JWTs become `[redacted <kind>]`, and each
  result reports a `redactions` count. Obvious placeholders (containing `EXAMPLE`, `YOUR`, `REPLACE`,
  `PLACEHOLDER`, `DUMMY` or `XXXX`) are left alone.
- **Hidden files** (`.env` and the like) are never returned. Reviews can name a hidden file and
  report a finding, but omit its text excerpts.
- **Linked skill folders** work when they contain a regular `SKILL.md`. The server skips manifests
  that are themselves links and refuses to return file contents if a cached physical folder becomes a link.
- **Per session**, the server returns at most 100 skill files and sets of instructions, and 20 MB of
  text, counting `read_skill_file` and the instructions in `get_skill` together. After that the agent is
  told to ask you. Long instructions are redacted before they're cut at 256 KB, so a key can't survive
  as a fragment.
- **Settings → MCP → Let Agents Read Skill Files** turns contents off entirely. Agents then get names,
  descriptions, locations and findings, but no `read_skill_file` tool, no instructions and no finding
  evidence. The setting adds `--no-file-contents` to the server command, so reconnect each agent
  after changing it (rows say **Reconnect to apply**).

## Run it yourself

```sh
"/Applications/Skills Atlas.app/Contents/MacOS/atlas" mcp [--project <path>] [--no-file-contents]
```

The server speaks JSON-RPC on stdin and stdout and exits when stdin closes. Warnings go to stderr.
Like the rest of the `atlas` tool, it works on a throwaway copy of Atlas's state, so it never changes
the app's files. It's built on the official [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk).
