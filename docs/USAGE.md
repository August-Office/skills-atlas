# Using Skills Atlas

## Find a skill

Use the search box to find a skill by name, description, source, or path. **Multiple versions** shows skills whose copies differ anywhere in the package, including supporting files. Skills that share a name but come from different sources are listed separately. To look inside a repo, use **Choose Project…** in the sidebar.

Atlas looks in the skill folders of every [supported agent](AGENTS.md). Shared folders and linked copies show up in the same library. Agent settings and project trust still determine which copies an agent loads.

Open **Plugin cache** to inspect what Codex has cached. The cache can contain older or inactive copies.

## Install or remove a copy

Choose **Install Skill** and point Atlas at a folder with a `SKILL.md`, or choose **Install Copy** on a skill you already have. The review lists every file Atlas will copy, including hidden and executable files. Atlas leaves out `.git`, `.DS_Store` and `__MACOSX`. If the folder changes after you review it, Atlas asks you to review it again. Pick an agent, then choose **Personal** or the project you’ve opened. Atlas records where its copy came from and when you installed it. For copies installed elsewhere, Atlas shows when it first saw the folder and any dates macOS reports.

Open **Discover** from Home or the sidebar to browse Skills.sh by topic, search by name, or paste a link to a skill. Select **Review…** to read the instructions and check the files before installing. Atlas sends your search to Skills.sh. See [Privacy](PRIVACY.md).

To add from a source instead, paste a GitHub or git link into **Add From a Source**, or choose a ZIP file or folder. You can also paste a Skills CLI command such as `npx skills@latest add emilkowalski/skills`, here or in the search field. Atlas reads the command but never runs it. It lists the source, narrows the list to any skills named with `--skill` or `owner/repo@skill`, and starts the review with the agents named with `--agent` (`-g` means personal folders). Atlas still shows the review before installing anything.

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

