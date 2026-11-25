# Using Skills Atlas

## Find a skill

Choose **Browse Library** on Home, then search by skill name, author, description, source, or path. Atlas shows a byline when a skill credits its author. If Atlas knows only the repository owner, it labels that name **Published by**.

Under **Library Tools**, **Multiple Versions** shows skills whose copies differ anywhere in the package, including supporting files. Skills that share a name but come from different sources are listed separately. To look inside a repo, use **Add Project…** in the sidebar.

Open a skill’s **Overview → Skill Dates** to see its publication and update dates when the author lists them. **Check GitHub History** looks up the first commit for the instruction file and the latest change to its folder. **Edited on this Mac** comes from the local copy.

Atlas looks in the skill folders of every [supported agent](AGENTS.md). Shared folders and linked copies show up in the same library. Agent settings and project trust still determine which copies an agent loads.

Open **Library Tools → Plugin Cache** to inspect what Codex has cached. Choose **Review Cache…** to see which plugin versions Atlas can move to Trash and why it keeps the others. Select the older versions you want to remove, then choose **Move to Trash**. This moves the entire selected version, including its skills and supporting files. To remove the only copy of a plugin you no longer need, uninstall the plugin in Codex.

## Install or remove a copy

Choose **Install Skill** > **From a Folder…** and pick a folder with a `SKILL.md`, or choose **Install Copy** on a skill you already have. The review lists every file Atlas will copy, including hidden and executable files. Atlas leaves out `.git`, `.DS_Store` and `__MACOSX`. If the folder changes after you review it, Atlas asks you to review it again. Pick an agent, then choose **All My Projects** or the project you’ve opened. Atlas records where its copy came from and when you installed it. For copies installed elsewhere, Atlas shows when it first saw the folder and any dates macOS reports.

Open **Discover** from Home or the sidebar to browse Skills.sh by topic, search by name, or paste a link to a skill. Select **Review…** to read the instructions and check the files before installing. Atlas sends your search to Skills.sh. See [Privacy](PRIVACY.md).

To install from a link, ZIP file or folder instead, paste a GitHub or git link into **Install From a Source**, or choose a ZIP file or folder. You can also paste a Skills CLI command such as `npx skills@latest add emilkowalski/skills`, here or in the search field. Atlas reads the command but never runs it. It lists the source, narrows the list to any skills named with `--skill` or `owner/repo@skill`, and starts the review with the agents named with `--agent` (`-g` means personal folders). Atlas still shows the review before installing anything.

When Atlas recognizes the source of a copy on this Mac, Discover shows **Installed** and opens that skill in your library. Atlas uses its install receipts and the Skills CLI lockfiles for GitHub skills in shared folders.

Choose **Remove Copies…** to pick what goes to Trash. If you select a linked copy, Atlas moves the link itself.

To remove many skills from one agent, select the agent in the sidebar, press **⌘A**, then **Delete**. Atlas lists the copies only that agent reads and moves them to Trash after you confirm. Folders that other agents share, such as `~/.agents/skills`, stay unless you choose **Also remove shared copies**, which removes those skills for the other agents too. ⇧-click and ⌘-click select several skills in any view.

## Update skills

Open **Library Tools → Updates** and choose **Check for Updates**. Atlas compares each skill installed from GitHub, through Discover or with the Skills CLI with its source, using one GitHub request per repository. Skills you copied in by hand or wrote yourself have no source to compare with.

Turn on **Check Daily** to have Atlas check once a day while it's open. The **Updates** row in the sidebar then shows how many skills have a newer version. Atlas never installs an update by itself: choose **Review Update…** to see the changes, or **Update All Without Local Changes…** for every skill you haven't edited. Atlas backs up the current copy first; restore it from the skill's **Versions** tab.

Without a token, GitHub allows 60 requests an hour. For a large library, add one with **GitHub Token…**. Atlas keeps it in your Keychain.

## Sync between Macs

1. Turn on iCloud Drive and install Skills Atlas on each Mac. Use the same Apple Account.
2. Open **iCloud Sync** in the toolbar and choose **Turn On** on each Mac.
3. Open a personal skill’s **Overview**. Under **Copies on This Mac**, open the location menu and choose **Add to iCloud**. Pick the agent if prompted.

Atlas puts the bundle in **iCloud Drive → Skills Atlas** and installs it in the matching agent folder on each Mac. Edits to instructions and supporting files sync while Atlas is open. If two Macs edit the same skill independently, Atlas keeps both copies and flags the conflict. **Sync Now** checks for changes right away.

Choose **Stop Syncing** in the location menu to remove the shared bundle from iCloud. Each Mac keeps its local copy. To remove a copy from just this Mac, use **Remove Copies…**. You can bring it back under **iCloud Sync → Removed from This Mac**.

Sync supports personal skill folders up to 32 MB. Keep symlinks and special files outside the bundle.

## See which models called a skill

Open **Library Tools → Activity** and choose **Scan Local History**. **Confirmed Uses** counts successful calls the agent recorded.
**Possible Uses** covers indirect signs, such as a model reading a skill’s `SKILL.md`. Open **Scan Details** and look under **What Atlas Read**
to see which agents had history on this Mac.

Turn on **Keep Between Launches** to save the activity index on this Mac. Choose **Clear** to forget the results.

## Command line

`atlas` runs the same library checks without the app, for scripts and CI. Build it with
`swift build -c release --product atlas`.

```
atlas list [--project <path>] [--json]
atlas health [--project <path>] [--json] [--fail-on info|warning|critical]
atlas lock verify --project <path> [--json]
atlas lock write --project <path>
atlas export inventory --output <path> [--format json|markdown]
```

`atlas health --fail-on critical` exits with 1 when a critical finding exists, and `atlas lock verify`
exits with 1 when the project has drifted from `skills-atlas.lock.json` or has no lockfile. Other exit
codes: 0 for success, 2 for a usage error, 3 for a runtime error. With `--json`, stdout holds one JSON
document and warnings go to stderr.

`atlas` makes no network requests, so `health` doesn't report available updates. It never installs,
removes or changes a skill. `lock write` and `export inventory` write only the file you name.
