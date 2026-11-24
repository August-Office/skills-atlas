<img src="assets/icon.svg" width="64" height="64" alt="">

# Skills Atlas

A local macOS app for inspecting and managing the Agent Skills on your Mac.

## Run on macOS

Requires macOS 14 or later and a Swift 6 toolchain. The first build fetches [Yams](https://github.com/jpsim/Yams) to parse skill frontmatter.

```sh
./scripts/build-app.sh
open ".build/Skills Atlas.app"
```

Run the core tests with `swift test`. The build script creates an ad hoc signed app for local use.

## What you can do

- Search skill names, descriptions, sources, and paths. Browse by agent, find differing copies of the same `SKILL.md`, and inspect Codex plugin cache entries. The app scans the cache when you first open that section.
- Open a skill to see its instructions, manifest metadata, package files, and discovery locations. Choose a project in the sidebar to include its skill folders.
- Use **Install Skill** or **Install Copy** to copy a skill bundle into a personal or project directory. Atlas records the installation time and source for its copies. For existing bundles it displays the first time Atlas saw them and available filesystem timestamps.
- Use the location menu to reveal a copy in Finder or move a copy installed by Atlas to Trash.
- Open **Activity → Scan Local History** and choose Claude Code or Gemini CLI to see observed model names, successful call counts, and last-use times. Atlas reads up to 200 recent local transcripts per scan, skips files larger than 32 MiB, and keeps summary counts in memory until cleared or the app exits.

## Coverage

Discovery covers standard local `SKILL.md` folders for [Codex](https://learn.chatgpt.com/docs/build-skills), [Claude Code](https://code.claude.com/docs/en/skills), [Cursor](https://cursor.com/docs/skills), [Gemini CLI](https://geminicli.com/docs/cli/using-agent-skills/), and [OpenCode](https://opencode.ai/docs/skills/), including shared directories and symlinked skill folders. The catalog identifies filesystem locations. Settings and project trust can affect whether an agent loads a skill. Codex plugin cache entries can include inactive or older copies.

Activity counts successful model-initiated invocations from supported transcript formats. It matches skill names across copies. Manual commands, other agents, and sessions without local transcripts are outside this coverage.

Skills Atlas operates on one Mac. Cross-Mac iCloud sync and cloud agent accounts are outside this version.
