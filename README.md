<img src="assets/icon.svg" width="64" height="64" alt="">

# Skills Atlas

Skills Atlas is a Mac app for the skills your coding agents read. Open a skill to see which folders it’s in and whether the copies have different instructions.

## Build and run

You’ll need macOS 14 or later and Swift 6. The first build downloads Yams to read YAML frontmatter. [Yams](https://github.com/jpsim/Yams)

```sh
./scripts/build-app.sh
open ".build/Skills Atlas.app"
```

The script builds and signs the app for local use. Run `./scripts/test.sh` to test the core library. It works with Xcode or with Command Line Tools alone. See [Architecture](docs/ARCHITECTURE.md) and the [Roadmap](docs/ROADMAP.md).

## Find a skill

Use the search box to find a skill by name, description, source, or path. **Multiple versions** shows skills whose copies differ anywhere in the package, including supporting files. Skills that share a name but come from different sources are listed separately. To look inside a repo, use **Choose Project…** in the sidebar.

Atlas looks in skill folders for Codex, Claude Code, Cursor, Gemini CLI, and OpenCode. Shared folders and linked copies show up in the same library. Agent settings and project trust still determine which copies an agent loads. [Codex](https://learn.chatgpt.com/docs/build-skills), [Claude Code](https://code.claude.com/docs/en/skills), [Cursor](https://cursor.com/docs/skills), [Gemini CLI](https://geminicli.com/docs/cli/using-agent-skills/), [OpenCode](https://opencode.ai/docs/skills/)

Open **Plugin cache** to inspect what Codex has cached. The cache can contain older or inactive copies.

## Install or remove a copy

Choose **Install Skill** and point Atlas at a folder with a `SKILL.md`, or choose **Install Copy** on a skill you already have. The review lists every file Atlas will copy, including hidden and executable files. Atlas leaves out `.git`, `.DS_Store` and `__MACOSX`. If the folder changes after you review it, Atlas asks you to review it again. Pick an agent, then choose **Personal** or the project you’ve opened. Atlas records where its copy came from and when you installed it. For copies installed elsewhere, Atlas shows when it first saw the folder and any dates macOS reports.

Open **Discover** from Home or the sidebar to browse Skills.sh by topic, search by name, or paste a link to a skill. Select **Review…** to read the instructions and check the files before installing. Atlas sends your search to Skills.sh.

When Atlas recognizes the source of a copy on this Mac, Discover shows **Installed** and opens that skill in your library. Atlas uses its install receipts and the Skills CLI lockfiles for GitHub skills in shared folders.

Choose **Remove Copies…** to pick what goes to Trash. If you select a linked copy, Atlas moves the link itself.

## Sync between Macs

1. Turn on iCloud Drive and install Skills Atlas on each Mac. Use the same Apple Account.
2. Open **iCloud Sync** in the toolbar and choose **Turn On** on each Mac.
3. Open a personal skill’s **Overview**. Under **Copies on This Mac**, open the location menu and choose **Add to iCloud**. Pick the agent if prompted.

Atlas puts the bundle in **iCloud Drive → Skills Atlas** and installs it in the matching agent folder on each Mac. Edits to instructions and supporting files sync while Atlas is open. If two Macs edit the same skill independently, Atlas keeps both copies and flags the conflict. **Sync Now** checks for changes right away.

Choose **Stop Syncing** in the location menu to remove the shared bundle from iCloud. Each Mac keeps its local copy. To remove a copy from just this Mac, use **Remove Copies…**. You can bring it back under **iCloud Sync → Removed from This Mac**.

Sync supports personal skill folders up to 32 MB. Keep symlinks and special files outside the bundle.

## See which models called a skill

Open **Activity → Scan Local History** and choose Claude Code or Gemini CLI. Atlas counts successful model calls by skill name across copies, then shows the models, counts, and last-used times.

Each scan checks up to 200 recent local transcripts and skips files over 32 MiB. Clear results or quit Atlas to discard the summary.
