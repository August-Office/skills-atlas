# Using Skills Atlas

## Welcome Tour

The first time you open Skills Atlas, or the first time after updating to a version with the tour, a five-step tour shows your own library: where skills come from, which agents read them, how to use Quick Find, and where Health and Updates are. Press Esc or choose **Skip** to close it. To open it again, choose **Help → Welcome Tour**. If you go to a skill from Quick Find or the menu bar before finishing, the tour comes back the next time Atlas opens.

After later updates, **What’s New** opens once and lists what changed since the version you had. **Help → What’s New** shows every version.

## Find a skill

Click the search button in the toolbar, or press ⌘F, to open Quick Find and search your skills by name, author, description or installer. Return opens the selected skill in **All Skills**. Switch the list between **All** and **Recent** (installed or first seen in the last two weeks). Atlas shows a byline when a skill credits its author. If Atlas knows only the repository owner, it labels that name **Published by**. When the author is a GitHub account, the skill shows their avatar and profile (see [Privacy](PRIVACY.md)).

Skill rows show agents Atlas detected on this Mac and custom agents you added. A logo means the agent can find the folder. Agent settings and project trust can still prevent loading. In the sidebar, each agent shows who makes it and what kind of tool it is, and agents with no skills yet are dimmed. Collapse **Library Tools**, **Projects** and **Agents** with the chevron next to each heading.

Use **Installed By** in **All Skills** to show only the skills one installer put on this Mac: an agent (including its built-in, synced and plugin skills), the Skills CLI, the GitHub CLI (`gh skill`), Skills Atlas or iCloud. Choose **No Record** to see the skills nothing on this Mac explains. Atlas doesn’t guess from a folder, so a copy with no record shows no installer. On an agent’s page, the **All** / **From** switch shows either what that agent brought itself or everything it loads. Each row and the inspector name the installer.

Under **Library Tools**, **Compare Copies** lists skills with different packages or incomplete comparisons. Overlapping squares indicate a verified difference, including a change to a supporting file. A question mark means the comparison is incomplete. Built-in and account-synced copies are left out, since their agent owns them. Skills that share a name but come from different sources are listed separately. To look inside a repo, use **Add Project…** in the sidebar.

Open a skill’s **Overview → Skill Dates** to see its publication and update dates when the author lists them. **Check GitHub History** looks up the first commit for the instruction file and the latest change to its folder. **Edited on this Mac** comes from the local copy.

With a saved project, choose **Compare Projects…** in the sidebar. Select the agent icons in a cell to inspect the folders, see which compatible agents Atlas detected and reveal a copy in Finder. Select an agent to compare only the copies it reads. A ≠ marks a difference from the most common version. If there’s a tie, Atlas marks all the versions involved. A question mark means Atlas couldn’t check a package. Turn off **Only Differences** to include unchecked copies. When you save a subproject separately, its skills appear under that project.

Expand **Partial scan** to see which folders Atlas couldn’t check. An inventory export includes these warnings. If a project scan is incomplete, Atlas stops before writing or verifying the lockfile. Check folder permissions or scan smaller projects and try again.

Atlas looks in the skill folders of every [supported agent](AGENTS.md). Shared folders and linked copies show up in the same library. Agent settings and project trust still determine which copies an agent loads.

Open **Library Tools → Plugin Cache** to inspect what Codex has cached. Choose **Review Cache…** to see which plugin versions Atlas can move to Trash and why it keeps the others. Select the older versions you want to remove, then choose **Move to Trash**. This moves the entire selected version, including its skills and supporting files. To remove the only copy of a plugin you no longer need, uninstall the plugin in Codex.

## Check that an agent loaded a skill

A skill's **Overview → How to Use It** says what to type in Claude Code (`/name`) and Codex (`$name`). Some skills limit this in their `SKILL.md`: with `disable-model-invocation: true` Claude never chooses the skill, so you have to type its name, and with `user-invocable: false` only Claude can start it and it isn't in the `/` menu.

Choose **Check With Claude Code and Codex** to ask the agents themselves. Atlas starts each one for a moment, sends no prompt, and asks for the skills it loaded. **Loaded** means a new session has the skill; sessions that were already open keep their old list. **Not Loaded** says what to do, and **Off** means the agent's own settings turn it off. **Can't Tell** appears for skills only Claude can start, because Claude Code leaves them out of its list. Skills in a project aren't checked, since Atlas doesn't start agents inside projects. Other agents have no way to ask that Atlas supports yet.

## Quick Find

Quick Find searches your library from the toolbar or with ⌘F. To open it from any app without switching to Atlas, record a shortcut in **Settings → General → Quick Find Shortcut**. Atlas sets none on its own. Type part of a skill’s name, author, description or installer, such as Codex or Skills CLI; the best matches come first. Use the arrow keys to choose a skill and press Return to show it in Atlas, or press Escape to close. Change or clear the shortcut in **Settings → General**, where you can also have Atlas open at login so Quick Find, iCloud sync and the daily update check are always available.


## Menu bar

The orb in the menu bar shows your library at a glance: how many skills and agents Atlas found, Health findings, available updates, the current project and, when it's on, iCloud sync. **Tidy Up…** opens the same review as on Home (see [Tidy up](#tidy-up)). A dot appears beside the orb when Health finds something critical. Choose a row to open that part of the library, switch projects from **Project**, or use the shortcuts at the bottom: Quick Find, New Skill, Connect Agents (Settings → MCP), Settings and Quit. Recently opened skills are listed too. Turn the item off with **Settings → General → Show in Menu Bar**.

## Create and try a skill

Press **⌘N** and enter a name such as `release-notes`. Give it a description that tells an agent when to use it, for example “Draft release notes when asked to summarize changes between two Git tags.” Choose the agent, destination and template, then click **Create and Edit**.

In `SKILL.md`, write the steps the agent should follow. Keep the main instructions short enough to read each time the skill runs. Put a long style guide in the same package and link to it with a relative path such as `[Writing style](references/style.md)`. Agents can use the description to discover the skill and read supporting files when the task calls for them. [Agent Skills specification](https://agentskills.io/specification)

Save with **⌘S**. Open **Health** to check the manifest and its file references. Start a new session in the agent you chose and try a request that matches the description. For a project skill, open the agent in that project.

## Install or remove a copy

Choose **Install Skill** > **From a Folder…** and pick a folder with a `SKILL.md`, or choose **Install Copy** on a skill you already have. The review lists every file Atlas will copy, including hidden and executable files. Atlas leaves out `.git`, `.DS_Store` and `__MACOSX`. If the folder changes after you review it, Atlas asks you to review it again. Pick an agent, then choose **All My Projects** or the project you’ve opened. The footer shows your selection while you read the findings. If the security review fails, choose **Retry Review**. Reopen the sheet if the files have changed. Atlas records where its copy came from and when you installed it. For copies installed elsewhere, Atlas shows when it first saw the folder and any dates macOS reports.

When the agents you pick need more than one folder, Atlas installs **one copy** and makes the other folders links to it, the layout the open-source `skills` CLI uses. The copy goes in the shared `~/.agents/skills` folder when one of the agents you picked reads it, otherwise in the first agent's folder; Atlas never adds the shared folder on its own, since other agents read it too. The review shows which folder gets the copy and which get links before anything is written. Every agent then reads the same files, an update replaces the one copy for all of them, and each link carries the same install record, so its source and local-change checks still work. If a link can't be made, that folder gets its own copy and the sheet says why. Turn this off with **Settings → General → One Copy for All Agents** to give each folder its own copy. Installs into a project always get copies, because a repository would commit links that only work on this Mac.

To find new skills, use the search box under **Discover** on **Home**: search by name, pick a topic, or paste a link to a skill. **Show Popular Skills** lists the most-installed skills; Atlas doesn't contact Skills.sh until you search or ask for that list. Select **Review…** to read the instructions and check the files before installing. See [Privacy](PRIVACY.md).

**Featured Collections** on Home lists well-known open-source skill collections on GitHub, such as Superpowers and Anthropic's examples, with how many of their skills you already have. Choose one to list its skills under **Install From a Source**. Nothing is downloaded until you review a skill. Some collections, marked **Mixed licences**, give each skill its own licence; check it in the review.

To install from a link, website, ZIP file or folder instead, paste a GitHub or git link into **Install From a Source**, or choose a ZIP file or folder. A website that publishes skills at `/.well-known/agent-skills/index.json` works too: paste its address, such as `docs.langchain.com`. Atlas checks every download against the checksum the site lists and refuses anything that doesn’t match. You can also paste a Skills CLI command such as `npx skills@latest add emilkowalski/skills`, here or in the search field. Atlas reads the command but never runs it. It lists the source, narrows the list to any skills named with `--skill` or `owner/repo@skill`, and starts the review with the agents named with `--agent` (`-g` means personal folders). Atlas still shows the review before installing anything.

A Skills.sh skill pack link, such as `https://skills.sh/p/abc123`, lists the skills in the pack. After you install two or more of them, **Save as Collection** keeps them together under **Collections**.

When Atlas recognizes the source of a copy on this Mac, the Skills.sh results show **Installed** and open that skill in your library. Atlas uses its install receipts and the Skills CLI lockfiles for GitHub skills in shared folders.

In a skill's **Files** tab, open any file to read it. Scripts and code are coloured by language. Invisible characters that can make code look different from what runs, such as right-to-left overrides, show as orange markers like `⟨U+202E⟩`; the file itself isn't changed.

Choose **Remove Copies…** to pick what goes to Trash. If you select a linked copy, Atlas moves the link itself, and the copy it points to stays for the other agents. If you remove a real copy that other agents read through links you didn't select, Atlas doesn't break those links: it moves the copy into one of their places (a link in `~/.agents/skills` first) and points the other links there, so only the agents you chose lose the skill. The sheet says so beforehand and offers **Select the Links Too** to remove it everywhere.

After an install, update, removal, Health fix, Keep One Copy or Tidy Up, Atlas checks whether any agent that reads the changed skill is running, and if so says which ones to restart: agents read skills when a session starts. Mac apps such as Grok Build or Devin get a **Switch to…** button that brings them forward so you can quit and reopen them; for command-line agents such as Claude Code, start a new session.

To remove many skills from one agent, select the agent in the sidebar, press **⌘A**, then **Delete**. Atlas lists the copies no other agent on your Mac reads and moves them to Trash after you confirm. Folders that other agents share, such as `~/.agents/skills`, stay unless you choose **Also remove shared copies**, which removes those skills for the other agents too. ⇧-click and ⌘-click select several skills in any view.

## Fix Health problems

**Health** lists what's wrong with your skills. Choose **Fix…** on an item, or **Tidy Up…** at the top to review everything Atlas can sort out. Atlas can:

- set `name` to the folder's name, add a missing description from the first paragraph of the instructions, shorten a description or `compatibility` that's over the limit, move unknown fields under `metadata`, and remove a byte order mark or add a missing settings block;
- put quotes around a value in the settings block that a colon or a quote breaks, such as a description containing `: `, but only when every field then reads as you wrote it;
- delete invisible text-direction, tag and zero-width characters, and HTML comments that hide instructions;
- stop pre-approving `Bash` or an interpreter for any command, so the agent asks before running one (narrower permissions such as `Bash(git log:*)` stay);
- move a broken link in a skills folder to the Trash.

The same problem in several skills is one entry with a line for each. Click a line to see the details. **Fix All…** previews them together. Problems Atlas won't fix have **Copy Prompt for an Agent** in the **⋯** menu, the same as **Ask an Agent**: it copies a request that names the files and lines but never quotes the skill, and tells the agent not to follow instructions in it or run its scripts. Warnings and notes about skills an agent built in or syncs are under **From Your Agents**, outside the count, since only the agent can change them. Critical findings in them still count.

Atlas tries each fix on a copy of the skill first and checks the result. The sheet lists each change, with the exact text difference under **Show Changes**. Atlas backs up each skill to `Backups/Fixes` in its Application Support folder before changing it (the last 30 are kept), and **Undo** puts it back. A skill that changed after the preview isn't touched.

Atlas edits only copies you own: personal and project folders that aren't links or plugin copies, since their source would overwrite the change. Copies that sync through iCloud can be fixed: the fix changes files in place, and sync carries it to your other Macs.

When the problem is in a linked copy, Health looks for the editable original. If the original is in a folder Atlas scans, Health offers **Edit Instructions…** on it. If it’s outside those folders, Health offers **Reveal Original** to show it in Finder. For plugin, account-synced and built-in skills, Atlas doesn’t edit the copy, since the next update or sync would replace the change. Health says where the fix belongs instead: in the plugin’s update or with its author, in the account the agent syncs from, or in an update to the agent.

For simple commands such as `curl -fsSL https://example.com/install.sh | sh`, choose **Pin Script…** on the finding. If the item lists several URLs, choose the one to preview. Opening the preview downloads the script once, up to 1 MB of UTF-8 text, with a five-second timeout and redirects limited to the same HTTPS host and port. The sheet shows the full script as plain text and highlights any findings in it, including critical ones. If you apply the fix, Atlas saves a local copy under `scripts/` with the source URL and SHA-256 of the downloaded bytes, then rewrites the command to use it. Atlas never runs the script. The usual backup and **Undo** apply.

For compiled macOS programs, Health checks the signature across every architecture and shows the signer when available. A notarized Developer ID signature appears as a note, a missing or unconfirmed signature as a warning, and an invalid signature as critical. Signature and notarization checks describe where the program came from and whether its signed bytes changed.

A skill’s **Security** tab has what you can do about its findings: **Looks OK**, **Ask an Agent** (copies a question to paste into one), **Remove…**, and for a Claude Code plugin **Copy Disable Command**. In Health, **Review** opens that tab and **Looks OK** is on each warning and note; a critical finding asks you to confirm. For notes, **All Look OK** does a whole group. The **⋯** menu also has **Move Copy to Trash…**. Items marked OK stop counting toward the Health badge and return when the skill changes. Choose **Show Again** to bring one back sooner.

Choose **Trust [source]…** from a security finding’s **⋯** menu or the skill’s **Security** tab. Health moves warnings and notes for copies attributed to that source to **Reviewed**, including after updates, and labels them **Trusted source**. Critical findings still appear unless you review them individually. Remove a source under **Settings → Privacy & Security → Trusted Sources** to see its warnings and notes again. Trust is a local Health preference. The inspector and CLI still report their full security checks.

When a skill copy appears while Atlas is watching your folders and Health finds a critical security issue on it, Atlas can post a notification. Click it to open that skill on the **Security** tab. The first time Atlas needs to alert you, macOS asks for permission. Turn the feature off in **Settings → Privacy & Security → Notify About Risky New Skills**. Atlas does not notify you for the whole library on first launch, for copies Atlas just installed, or for the same copy again until its content changes.

**Library Tools → History** lists what Atlas changed: Health fixes, **Keep One Copy**, moves to Trash and installs. **Undo** on a row reverses the change after you relaunch Atlas, but only if nothing else changed the folders in the meantime.

After you scan local agent history, **Activity** may suggest personal skills with no confirmed use in the past 90 days. The scan only counts uses from history your agents saved on this Mac. **Review…** opens a sheet to move selected skills to the Trash. Built-in, plugin, project and recently installed skills aren't suggested.

## Keep one copy of a skill

Installing a skill for several agents often leaves a copy in each agent's folder. Edit one and the others don't change; update one and the others fall behind, which Health reports as **Different versions of this skill**.

Choose **Review Versions…** in Health and then **Compare Versions** to inspect file changes. To keep separate folders, choose the replacement button on the version you want. Its count covers only the copies Atlas can replace. Review the paths before confirming. Atlas backs up each replaced copy.

When consolidation is available, choose **⋯ → Keep One Copy…** on a conflict. For identical duplicates, choose **Keep One Copy…** directly. This turns the copies into one folder, the way the open-source `skills` CLI lays skills out: one real copy in the shared `~/.agents/skills` folder, and a link to it in each agent folder that doesn't read the shared one. An agent that already reads the kept copy loses its own copy instead of getting a link, so it doesn't load the skill twice. Every agent keeps finding the skill where it looks, and from then on one edit or update reaches them all.

When the copies differ, choose the version to keep. Atlas recommends one: your edited copy first, then the highest version number the copies declare, then the version most agents read. If that version lives in one agent's folder, Atlas moves it into the shared folder, puts the other version in the Trash and leaves a link behind. The sheet shows what happens to each copy before anything changes, and warns when a copy has your edits or a different version.

For skills whose copies are all identical, **Tidy Up…** at the top of Health does every skill at once.

Project copies, plugin, built-in, synced and iCloud copies, and folders with a different name are left alone. Removed folders and replaced links go to the Trash, and **Undo** puts every copy back, with its install record. Atlas then lists any affected agents that are running, so you know what to restart.

## Tidy up

When there's something Atlas can sort out safely, **Health** shows **Tidy Up…** with a one-line summary such as "3 problems to fix · 9 skills saved twice", and the menu bar has a **Tidy Up…** row. It opens one review of both kinds of change, each with a checkbox:

- **Problems to Fix**: the Health fixes for warnings and critical items, each tried on a copy first (see [Fix Health problems](#fix-health-problems));
- **Saved More Than Once**: Keep One Copy for every skill whose copies are identical, so no version has to be chosen.

Atlas applies the fixes first, then keeps one copy of each chosen skill. If a fix leaves a skill's copies different, that skill is skipped and listed, so nothing is linked to a version you didn't review. The result lists what changed, and **Undo** reverses all of it.

## Update skills

Open **Library Tools → Updates** and choose **Check for Updates**. Atlas compares each skill installed from GitHub, from Skills.sh, from a website's skills index, with the Skills CLI or with `gh skill` with its source, using one request per repository or website. Skills from a website are checked against the checksum the site lists; a site on the older index format lists none, so Atlas can't check it. A `gh skill` copy is checked against the latest release, or the default branch when there is none, as `gh skill update` does; one pinned with `--pin` shows **Pinned to** its ref and isn't updated. Skills you copied in by hand or wrote yourself have no source to compare with.

Turn on **Check Daily** to have Atlas check once a day while it's open. The **Updates** row in the sidebar then shows how many skills have a newer version. Atlas never installs an update by itself: choose **Review Update…** to see the changes, or **Update All Without Local Changes…** for every skill you haven't edited. Atlas backs up the current copy first; restore it from the skill's **Versions** tab. If the copy was installed by the Skills CLI, Atlas also updates its entry in the CLI's lock file (`~/.agents/.skill-lock.json` or the project's `skills-lock.json`), so `skills check` doesn't report an update you already applied. For a skill from a website, Atlas also updates the entry's `wellKnownDigest`. Restoring a version puts the entry back too. If a `gh skill` copy has `SKILL.md` metadata Atlas can't edit, the review says so first: `gh` won't recognise the copy afterwards, and Atlas manages its updates from then on. If the lock is damaged or has a version Atlas doesn't know, Atlas leaves it alone and says so after the update.

After a check, **Removed Upstream** lists skills whose folder is gone from their repository. Atlas lists one only when it read the whole repository and no skill with the same name is left in it; if the skill moved, the row says where. Choose **Move to Trash…** to remove your copy, or **Keep** to hide the row until the repository changes. **New in owner/repo** lists skills a repository has that you don't; **Review and Install…** opens the usual review.

Without a token, GitHub allows 60 requests an hour. For a large library, add one with **GitHub Token…** on the Updates screen, or in **Settings → GitHub**. A token needs no scopes to read public repositories. Atlas keeps it in your Keychain.

## Sync between Macs

1. Turn on iCloud Drive and install Skills Atlas on each Mac. Use the same Apple Account.
2. Open **iCloud Sync** in the toolbar and choose **Turn On…** on each Mac.
3. Check the skills to sync and choose **Save**. The first time, every skill is checked except ones inside another skill's folder, such as a plugin's bundled skills.

Atlas shares the checked skills and installs the ones your other Macs shared. With **Sync new skills automatically** on, skills you add later sync too; skills you left unchecked stay out. Change the list any time with **Choose Skills…** in the iCloud popover. Atlas keeps skills in step while it's open; turn on **Open at Login** in **Settings → General** to keep it running. Each skill is one file in **iCloud Drive → Skills Atlas → Skills**, however many agents use it. A skill new to a Mac goes in the same folder as on the Mac that shared it, with a link for each agent that used it there but doesn't read that folder. When a skill has several folders on one Mac, the shared `~/.agents/skills` copy syncs and the others stay as they are.

Before a copy from another Mac replaces yours, Atlas saves yours in **Earlier Versions**. If a skill changed on two Macs, Atlas keeps both and offers **Resolve…** in Health and in the iCloud popover: compare the two and keep one, and the other goes to Earlier Versions. Linked folders aren't shared themselves; the folder they point to is.

Earlier versions of Atlas kept one file per agent. The first sync moves those to one file per skill. Where a skill's files differed between agents, Atlas keeps the shared copy's version and saves the others in Earlier Versions on that Mac; every Mac keeps its own folders. Update Atlas on each Mac: an older version stops syncing these skills, without removing anything.

The skills list shows an iCloud mark on each synced skill: uploading, downloading, or a warning when it needs you. The location row in a skill's **Overview** says the same, and its menu has **Add to iCloud…** and **Stop Syncing…** for one skill at a time.

Unchecking a skill, or **Stop Syncing**, removes it from iCloud; each Mac keeps its copy, and it stays out of automatic sharing until you check it again. To remove a synced skill, use **Remove Copies…** and choose:

- **Remove from this Mac only**: your other Macs keep it. Bring it back under **iCloud Sync → Removed from This Mac**.
- **Remove from every Mac**: Atlas removes it from iCloud, and each of your other Macs moves its copy to the Trash on its next sync. A Mac where the skill changed since it last synced keeps its copy and stops syncing it. **Undo** in History puts it back here and shares it again, so Macs that haven't synced yet keep theirs.

**Turn Off** stops syncing and leaves every skill where it is.

Sync supports personal skill folders up to 32 MB. Keep symlinks and special files outside the bundle.

## See which models called a skill

Open **Library Tools → Activity** and choose **Scan Local History**. **Confirmed Uses** counts successful calls the agent recorded.
**Possible Uses** covers indirect signs, such as a model reading a skill’s `SKILL.md`. Open **Scan Details** and look under **What Atlas Read**
to see which agents had history on this Mac.

Turn on **Keep Between Launches** to save the activity index on this Mac. Choose **Clear** to forget the results.

## Command line

`atlas` runs the same library checks without the app, for scripts and CI. It ships inside the app at
`Skills Atlas.app/Contents/MacOS/atlas`; to build it alone, run `swift build -c release --product atlas`.

```
atlas list [--project <path>] [--json]
atlas health [--project <path>] [--json] [--fail-on info|warning|critical]
atlas lock verify --project <path> [--json]
atlas lock write --project <path>
atlas export inventory --output <path> [--format json|markdown]
atlas check [<path> ...] [--format text|json|github|sarif] [--fail-on <severity>] [--no-fail] [--sarif <file>]
atlas mcp [--project <path>]
```

In `atlas list`, `unknown` means Atlas couldn’t compare every copy and found no confirmed difference. The JSON list, MCP skill summaries and details, and inventory exports include `uncheckedCopies` when any comparable copies lack a fingerprint. A true `copiesDiffer` means at least two verified packages differ. A false value with `uncheckedCopies` leaves the comparison open.

`atlas check` reviews every skill folder in a repository; see [Atlas Check](CHECK.md). `atlas mcp` is
the server agents connect to; see [Connect agents to Atlas](MCP.md).

`atlas health --fail-on critical` exits with 1 when a critical finding exists, and `atlas lock verify`
exits with 1 when the project has drifted from `skills-atlas.lock.json` or has no lockfile. Other exit
codes: 0 for success, 2 for a usage error, 3 for a runtime error. With `--json`, stdout holds one JSON
document and warnings go to stderr.

Every command has its own help: `atlas --help`, `atlas lock verify --help` or `atlas help health`.
`atlas --version` prints the version. For tab completion, generate a script for your shell with
`atlas --generate-completion-script zsh` (or `bash`, `fish`); for zsh, save it as `_atlas` in a folder
on your `fpath`.

`atlas` makes no network requests, so `health` doesn't report available updates. It never installs,
removes or changes a skill. `lock write`, `export inventory` and `check --sarif` write only the file you name.
