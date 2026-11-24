<img src="assets/icon.svg" width="64" height="64" alt="">

# Skills Atlas

Skills Atlas is a Mac app for the skills your coding agents read. Open a skill to see which folders it’s in and whether the copies have different instructions.

## Build and run

You’ll need macOS 14 or later and Swift 6. The first build downloads Yams to read YAML frontmatter. [Yams](https://github.com/jpsim/Yams)

```sh
./scripts/build-app.sh
open ".build/Skills Atlas.app"
```

The script builds and signs the app for local use. With Xcode selected, run `swift test` to check the core library.

## Find a skill

Search by name, description, source, or path. **Multiple versions** shows skills whose `SKILL.md` files differ. To include a project’s skills, choose it from the sidebar.

Atlas looks in folders for Codex, Claude Code, Cursor, Gemini CLI, and OpenCode, including shared folders and symlinks. Agent settings and project trust determine which copies an agent loads. [Codex](https://learn.chatgpt.com/docs/build-skills), [Claude Code](https://code.claude.com/docs/en/skills), [Cursor](https://cursor.com/docs/skills), [Gemini CLI](https://geminicli.com/docs/cli/using-agent-skills/), [OpenCode](https://opencode.ai/docs/skills/)

Open **Plugin cache** to inspect what Codex has cached. The cache can contain older or inactive copies.

## Manage copies

Choose **Install Skill** and point Atlas at a folder with `SKILL.md`, or choose **Install Copy** on a skill you already have. Pick an agent and a personal or project folder. Atlas records where its copy came from and when you installed it. For copies installed elsewhere, Atlas shows when it first saw the folder and any dates macOS reports.

Use a copy’s location menu to reveal it in Finder. The same menu can move copies installed by Atlas to Trash.

## See which models called a skill

Open **Activity → Scan Local History** and choose Claude Code or Gemini CLI. Atlas counts successful calls by skill name across copies and shows the models, counts, and last-used times.

Each scan checks up to 200 recent local transcripts and skips files over 32 MiB. Clear results or quit Atlas to discard the summary.
