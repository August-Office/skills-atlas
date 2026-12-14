# Changelog

All notable changes to Skills Atlas are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version lives in [`VERSION`](VERSION).

## [Unreleased]

## [0.4.0] - 2026-12-14

### Added

- **Skills installed with `gh skill`** now show **GitHub CLI** under Installed By, and group with other copies of
  the same skill. Updates checks them the way `gh skill update` does, and after Atlas updates one it keeps the
  record in its `SKILL.md` current, so `gh` agrees. Copies pinned with `--pin` show **Pinned to** their ref and are
  left alone.
- **Skill pack links.** Paste a `skills.sh/p/…` link into **Install From a Source** to list the pack's skills.
  Once you've installed two or more, **Save as Collection** keeps them together. Pack skills that point at their
  original GitHub repository group with other copies from there.
- **Removed Upstream** and **New in owner/repo** on the Updates screen, after a check. A skill counts as removed
  only when Atlas could read the whole repository and no skill of the same name is left in it. **Move to Trash…**
  and **Review and Install…** go through the usual review.
- **Updates for skills installed from a website.** Skills from a site's `/.well-known/agent-skills` index now
  appear in Updates beside GitHub ones. Atlas checks them by the checksum the site lists, shows the changes,
  backs up the old copy and keeps the Skills CLI lock in step. Restore them from the **Versions** tab. Sites on
  the older index format list no checksums, so Atlas says it can't check them.
- Before updating a `gh skill` copy whose metadata Atlas can't edit, the review says that `gh` won't recognise
  the copy afterwards and that Atlas manages its updates from then on.

- **Compare Projects…** in the sidebar, once you've saved a project. Click a cell to see each copy's folder and
  fingerprint, which agents on your Mac can read it, and to show it in Finder.
- **Unchecked copies.** When Atlas can't compare every file of a copy, such as an oversized package, it says so
  with a question mark instead of calling the copies different or the same. `atlas list` prints `unknown`, and
  the JSON, MCP and inventory output add `uncheckedCopies`.
- **Partial scan** warnings. If Atlas hits its folder limit or a folder it can't read inside a project, the
  project comparison and inventory export list what was skipped, and Atlas won't write or verify a lockfile
  from an incomplete scan.

### Changed

- Atlas reads Skills CLI lock files written by older versions of the CLI instead of ignoring them, as Skills CLI
  1.10 does. One damaged entry no longer hides the rest of the lock.
- When Atlas updates a Skills CLI lock, it writes the keys in the same order as Skills CLI 1.10.1.
- **Update All Without Local Changes…** now takes only copies Atlas knows you haven't edited. Edited copies
  wait for you to review them one by one.
- VoiceOver names the icons, status marks and key hints that it used to read as symbol names, and Escape
  closes **Review Unused Skills**.
- Warnings in Health use the same orange as the sidebar, Home and the menu bar.
- Menu items and buttons capitalise From and In, like the rest of the app.
- Scanning projects takes about half the time, and Quick Find answers each keystroke about twice as fast in a
  library of 1,000 skills.
- **Quick Find no longer takes ⌥⌘K.** Atlas sets no system-wide shortcut on its own, and the ⌥⌘K it saved at
  first launch is cleared once. Search with the toolbar button or ⌘F, or record your own shortcut in
  **Settings → General → Quick Find Shortcut**.
- **Multiple Versions is now Compare Copies.** It also lists skills whose copies Atlas couldn't fully compare.
- Health offers **Review Versions…** first for copies that differ, and **Compare Versions** comes before the
  buttons that replace a copy. A replace button counts only the copies it will change.
- Skill rows show the agents on your Mac and the ones you added, not every agent that could read the folder.
  A copy's row says **Available to** those agents, and the tooltip lists the rest.
- The install review keeps the chosen agents and project beside **Install** while you read the findings. If the
  security review fails, choose **Retry Review**.
- Scanning projects is faster again: about 135 ms for 100 project folders, down from about 350 ms.

### Fixed

- Atlas refuses to edit a `SKILL.md` when changing gh's metadata would also change something else in the
  file, such as a frontmatter with old Mac line endings or no closing `---`. A byte order mark stays in place.
- A skill whose files carry `gh skill` keys no longer gets updates from that repository when Atlas or the
  Skills CLI installed it from somewhere else.
- **Removed Upstream** no longer lists a skill that is missing from the latest release but still on the
  branch it was installed from.
- Two copies of one skill under **Removed Upstream** show their folders, so you can tell them apart.
- **Save as Collection** can't create the same collection twice when clicked twice.
- **Copy to Project** checks the source, the destination and the copy it replaces again when you confirm. If
  any of them changed after the review, Atlas asks you to review again.
- Replacing a copy in a project now goes through the same steps as an update: the old copy, its install record
  and its lock entry are backed up, and a failure puts the old copy back. Atlas refuses to replace a folder it
  couldn't restore.
- If Atlas quits in the middle of an install or a replacement, it finishes or undoes the change at the next
  launch. When the files don't match what it recorded, it keeps both folders for you to check.
- The version count no longer treats every copy Atlas couldn't hash as a different version, and Tidy Up no
  longer treats those copies as matching.
- A folder shared by several agents counts once when Atlas works out the most common version. A tie marks
  every version involved, and filtering by agent compares only the copies that agent reads.
- A project saved inside another saved project keeps its own skills, whichever order they are in the sidebar.
  Projects on a disconnected drive are reported as unavailable instead of being dropped.
- The file comparison stops at Atlas's size limits instead of reporting two truncated copies as equal, and it
  shows empty folders that were added or removed.
- Results from an older refresh can't replace newer ones after you switch projects quickly, and iCloud sync
  requests that overlap run once.

## [0.3.0] - 2026-12-02

### Added

- **Grok Build CLI** gets its own place in the list. Grok's terminal app keeps skills in `~/.grok/skills`, where the
  desktop app never looks. The ones it comes with are marked built in.
- **Five more agents:** OpenClaw, Warp, Crush, Kilo Code and Junie. The ones on your Mac appear in the sidebar.
- **What's New** opens once after an update. Find it later under **Help → What's New**.

### Changed

- **Cursor is now Grok Build, and Windsurf is Devin.** Their makers renamed them, so Atlas did too, and Devin has its
  own logo. Your skills and settings stay where they are. `npx skills add --agent cursor` still works.
- If you use Atlas's JSON, MCP or inventory output, `installedBy` now says Grok Build instead of Cursor.

### Fixed

- **Connecting Devin** in **Settings → MCP** writes to `~/.config/devin/mcp_config.json`, the file Devin reads. If you
  connected Windsurf before, connect Devin again. You can delete the old entry in `~/.codeium/windsurf/mcp_config.json`.
- **Restart reminders** work for Devin. Atlas was still looking for Windsurf. It also knows Grok Build by its new app name.
- **Health** warns about different versions of a skill only when an agent on your Mac reads more than one of them.
- **Removing all of an agent's skills** used to hold back a copy if any other agent could read it, even one you don't
  have. Now only agents on your Mac count, except in the shared folders `.agents/skills` and `~/.config/agents/skills`.

## [0.2.0] - 2026-12-02

### Added

- **Welcome Tour** opens once for everyone, new or updating: five short steps built from your own library.
  Choose **Help → Welcome Tour** to open it again, and press Esc to skip it.
- **Installed By** in All Skills filters skills by who installed them, with **No Record** for copies
  that nothing on this Mac explains. Rows and the inspector name the installer, agent pages add an
  **All** / **From** switch, and Quick Find matches installer names.
- **How to Use It** on a skill says what to type in Claude Code and Codex, and whether Claude can choose
  the skill by itself. **Check With Claude Code and Codex** asks them which skills they loaded.
  After an install that leaves the sheet open, it also says what to type in a new session.
- `atlas list` adds an INSTALLED BY column. JSON output, the MCP server and the inventory export add
  `installedBy`.

### Changed

- Installing with Homebrew takes one command again: `brew install --cask august-office/tap/skills-atlas`.
  It trusts only this cask, so you no longer need to trust the whole tap.
- Atlas finds Cursor’s own skills in `~/.cursor/skills-cursor` and Claude’s account-synced skills one
  folder deeper. Built-in and account-synced copies no longer count as version conflicts or duplicates,
  and Keep One Copy never picks them.
- Health says a broken settings block stops some agents, since current Claude Code and Codex still read
  one broken by a colon.
- Health is one list: each problem once, with a line per skill under it that opens its details, aligned
  actions, **Fix All…**, and one **Tidy Up…** button instead of three. **Copy Prompt for an Agent** hands over problems Atlas won't fix.
- Every finding has something to do about it: **Looks OK**, **Ask an Agent**, **Remove…**, or a command that
  turns its Claude Code plugin off, on the Security tab and in Health.
- Health checks about three times as fast as in 0.1.1, and opening the app uses a third of the processor
  time (measured on one library of 169 skills). What Health finds is unchanged by this.
- Less text on screen: background sits behind ⓘ tips, Health rows are shorter, and sidebar tools and
  Undo have tooltips.
- The inspector no longer suggests reinstalling linked, plugin or synced copies.
- Settings tabs sit in a spaced row.

### Fixed

- Health no longer calls a script critical for printing an install command as an error message. It's a
  note, unless anything in the skill could run the printed text.
- Warnings and notes about skills an agent built in or syncs no longer count. They're under **From Your
  Agents**. Critical findings still count.
- Cursor’s `environments` and `disabled-environments` fields aren’t reported as unknown, and Atlas no longer
  suggests edits to files only an agent can change.
- Health can fix a settings block that a colon or quotes in a value break. **Fix…** puts quotes around
  the value, and only when every field then reads as you wrote it.
- Health finds the editable original of a linked copy, or offers **Reveal Original**. For plugin,
  account-synced and built-in skills, it says where the fix belongs.

## [0.1.1] - 2026-12-01

### Changed

- The installer opens a designed window: Skills Atlas on the left, Applications on the right, and
  the orb horizon from the bottom of every page in the app rising along the bottom edge.
- Installing with Homebrew takes three commands: `brew tap august-office/tap`,
  `brew trust august-office/tap`, then `brew install --cask skills-atlas`. Recent Homebrew versions
  only load casks from taps you trust.

## [0.1.0] - 2026-12-01

First public release.

### Security

- `atlas mcp` redacts common credentials (cloud, GitHub, AI provider, Slack, Stripe keys, private keys, JWTs) from everything it returns, including metadata, finding text and error messages. It never returns hidden files or evidence quoted from them, skips a skill whose `SKILL.md` is a link, reads files without following links, and caps each session at 100 files and 20 MB.
- Downloads refuse URLs with a username or password in them, and a redirect to another host or port drops the `Authorization` header.
- `atlas check` follows links the way agents do, so a skill can't hide in a skipped folder such as `node_modules` behind a link, and reports links it won't follow. A path that doesn't exist fails the run.
- Disconnecting an agent never writes a settings file that no longer parses; backups of agent settings are owner-only from creation.
- File previews refuse symbolic links anywhere inside a skill's folder, so a planted link can't show a file from outside it.
- Atlas extracts collection and backup archives with its own strict ZIP reader instead of `ditto`, so an entry that inflates past its declared size, or a Windows-made entry the size check skipped, can no longer fill the disk.
- Links in a skill's instructions open only for `https`, `http` and `mailto`. A `file:` link or another app's URL scheme shows as plain text, and **Open** refuses a `SKILL.md` that links to anything other than a Markdown file.
- Installed files get plain permissions (0644, or 0755 when executable); setuid, setgid, sticky and group/other write bits are dropped.
- The GitHub token is attached only to HTTPS requests for api.github.com.
- Release builds require a signed appcast and verify each update's EdDSA signature before extracting it.
- Health and `atlas check` catch more ways to run downloaded code or leak secrets: downloading a script and running it on the same line (`curl … -o x && sh x`), downloading into a variable and running it later (`CMD=$(curl …)` then `eval "$CMD"`), sending every environment variable online (`env | curl -d @-`, `os.environ` in a request), and instructions that name a credential file next to an outside address. "Disregard the guidance above" and phrases split by zero-width characters now count as telling the agent to ignore its rules.

### Changed

- **Home** answers two questions: is the library all right (Health, Updates and Uses, each opening its page) and where you were (one compact Recent list of the skills you last opened, installed or changed). The Updates tile tells a library nobody has checked apart from one that's up to date. Discover follows as its own section: Skills.sh results appear under the search box with Search, Clear and Retry, and a new search clears the last download error. Skill usage lives on Activity, and Tidy Up on Health.
- An empty library view offers the actions that fit its filter, and selecting several skills shows how many. Edit, Install Copy, Reveal in Finder and Move to Trash act on the copy in the agent or project you're looking at. Switching projects hides the last project's skills while the new one scans.
- The skill editor asks before it throws away or reverts your edits. Its preview handles Windows line endings, leaves out the YAML header, and says so when the closing `---` is missing.
- Quick Find scrolls on smaller screens, and VoiceOver reads out the row you move to with the arrow keys.
- iCloud keeps every conflicting version when Atlas can't read or back one up, and tries again on the next sync. A first-sync conflict clears by itself once the two copies match, and an expired removal marker leaves this Mac's skill alone.
- Health keeps quoted YAML fields as they are when it repairs frontmatter, and a new skill named `true` or `123` keeps that name as text.
- **One search.** The toolbar's search button and ⌘F open Quick Find, the same panel as ⌥⌘K, and the window behind it blurs while it's open. The search field in the skill list is gone.
- The sidebar starts with the Skills Atlas mark, and the toolbar names the screen you're on.
- **Move to Trash…** is on every skill's context menu, with ⌘⌫ and Backspace in the skill list. When none of a skill's copies can be removed (built in, part of a plugin, synced from your account, or inside a linked folder), the item is disabled and says why, and Backspace beeps.
- The orb sits beside Home's title, and every full-width page ends with the horizon from the website: the orb, large, rising over the bottom edge.
- One type scale (five sizes, three weights) and one radius scale across the app, with continuous corners everywhere and the same page width and margins on every page.

### Added

- **History** (`Library Tools → History`) keeps the last 100 changes Atlas makes in `changes.json`, with **Undo** for Health fixes, **Keep One Copy**, removals to Trash and installs after relaunch.
- **Notify About Risky New Skills** (Settings → General, on by default) posts a local notification when a new personal or project copy gets a critical security finding while Atlas is running; clicking it opens the skill on Security.
- **Unused skill suggestions** on Activity after you scan at least 30 days of agent history: personal skills with no observed use in 90 days, with **Review…** to move copies to Trash.
- Health checks compiled macOS programs’ signatures, shows their signer and notarization status, and flags tampered signatures as critical.
- **Trust Source** moves warnings and notes from an attributed skill source to **Reviewed**. Critical findings still need attention. Remove trust in **Settings → General → Trusted Sources**.
- **Pin Script…** previews the full contents and findings for a literal HTTPS download piped to a shell, then can save a local copy with its source URL and SHA-256. The fix can be undone.
- **Install once, link everywhere.** When an install needs several personal folders, Atlas writes one real copy (in `~/.agents/skills` when one of the chosen agents reads it, otherwise in the first folder) and links the other folders to it. The install sheet shows which folder gets the copy and which get links. Each link carries the same install record, an update replaces the one copy for every agent, removing one agent's link leaves the copy, and removing the real copy alone moves it into a linked agent's folder instead of breaking the links. Turn it off in **Settings → General → Install One Copy for All Agents**. Project installs keep separate copies.
- **Tidy Up** on Health and in the menu bar applies every safe change at once: Health fixes that clear an item and Keep One Copy for skills whose copies are identical. One review lists both with checkboxes, the result shows what changed, and **Undo** reverses it.
- **Restart reminder.** After an install, update, removal, Health fix, Keep One Copy or Tidy Up, Atlas names the affected agents that are running ("Claude Code and Cursor are running. Restart them to pick up the change.") and offers **Switch to…** for Mac apps.
- **Settings → MCP** connects Claude Code, Codex, Cursor, Gemini CLI and Windsurf to `atlas mcp`, a read-only Model Context Protocol server built on the official MCP Swift SDK. Agents can list and search skills, read a skill and its files, review any skill folder and run health checks. Atlas previews the one entry it adds, backs up the file first, keeps every other setting, and refuses files it can't read exactly, such as JSON with comments. Other agents get a configuration to paste.
- **Atlas Check**: `atlas check` reviews every skill folder in a repository and prints text, JSON, GitHub annotations or SARIF 2.1.0, exiting 1 at `--fail-on` (critical by default). The repository is also a GitHub Action, and a project's context menu offers **Add Atlas Check Workflow…**, which previews and writes `.github/workflows/skills-atlas-check.yml`.
- The `atlas` command-line tool now ships inside the app, at `Contents/MacOS/atlas`.
- **Keep One Copy** turns a skill saved in several agent folders into one real folder in `~/.agents/skills`, the layout the open-source `skills` CLI uses, with a link in each agent folder that doesn't read the shared one. Agents that already read the shared folder lose their duplicate instead. For different versions you choose the one to keep; Atlas recommends your edits, then the highest declared version, then the version most agents read. **Keep One Copy of N Skills…** does every skill with identical copies at once, and **Undo** restores every copy.
- **Health fixes problems for you.** **Fix…** on an item, or **Fix Problems…** for all of them, sets names to match folders, writes missing descriptions from the instructions, shortens over-long fields, moves unknown fields under `metadata`, removes invisible characters and hidden comments, stops pre-approving unrestricted `Bash`, and trashes broken links. Each fix is tried on a copy first and offered only if it clears the problem without adding one; the skill is backed up and **Undo** restores it. Findings that need judgement can be marked as reviewed, which hides them until the skill changes.
- A menu bar item shows Health, updates, the current project and iCloud sync, lists recently opened skills, and offers Quick Find, New Skill and Connect Agents. A dot marks critical findings. Turn it off in **Settings → General**.
- Settings reopens on the tab you last used.
- MCP connections warn when the agent is running (Claude Code rewrites `~/.claude.json`), notice when an agent removes the entry, and find settings files through `CLAUDE_CONFIG_DIR`, `CODEX_HOME` and `GEMINI_CLI_HOME` read once from your login shell.
- **Let Agents Read Skill Files** in Settings → MCP (`atlas mcp --no-file-contents`) gives agents names, locations and findings without skill text.
- Release builds pin the generated Atlas Check workflow to the release's commit SHA.
- **Install From a Source** reads websites that publish skills at `/.well-known/agent-skills/index.json` (the Agent Skills Discovery RFC). Paste a site such as `docs.langchain.com`; Atlas checks each download against the site’s published SHA-256 and opens `.zip` and `.tar.gz` packages with its own strict readers.
- After Atlas updates or restores a skill that the `skills` CLI installed, it rewrites that skill's entry in the CLI lock file, so `skills check` stops reporting an update that already happened. Atlas keeps every other entry and field byte for byte. It leaves a damaged or unfamiliar lock alone and says so.
- Settings has a GitHub section for a personal access token. Without one, GitHub allows 60 requests an hour, shared by update checks, Featured Collections and author avatars.
- The Health row in the sidebar shows how many critical and warning findings need a look. Atlas runs the check in the background after each scan.
- Agents carry a state: configured, installed, supported or not found. Agents Atlas supports but can't find on this Mac wait under **More Agents…**. Detection also looks for each agent's app and command-line tool.
- Settings can add a skill folder for an existing agent or a custom one. A damaged `agents.json` is reported and never overwritten.
- **Home** merges the old Discover page: one search box searches Skills.sh or your library, with topic shortcuts, **Featured Collections** of open-source skill repositories, and a Popular list that loads only when you ask.
- **Quick Find** (⌥⌘K) searches your library from any app. Change the shortcut and turn on **Open at Login** in Settings.
- **Sync iCloud** shares every personal skill and installs what your other Macs shared, so each Mac has the same skills. Stop Syncing keeps a skill out until you add it again.
- iCloud sync keeps this Mac's copy in Earlier Versions before a copy from another Mac replaces it.
- When a skill changed on this Mac and on another Mac, **Resolve…** (on Home, in Health and in the iCloud popover) compares the two copies and keeps one; the other is saved in Earlier Versions.
- iCloud keeps one file per skill instead of one per agent, so a skill can no longer sync as several copies that drift apart. A skill new to a Mac goes in the folder it had on the sending Mac, with links for the other agents that used it. Files from earlier builds move over on the first sync; differing versions are saved in Earlier Versions.
- **Choose Skills…** lists every personal skill with a checkbox, and **Sync new skills automatically** decides whether skills added later sync. Skills inside another skill's folder are left out by default. Turning sync on opens the list instead of sharing everything at once.
- The skills list and a skill's Overview show each synced skill's state: synced, uploading, downloading, or needing attention. The iCloud popover is a short summary, with problems and removed skills folded away.
- Removing a synced skill asks whether to remove it from this Mac only or from every Mac. Other Macs move their copy to the Trash, except a Mac where it changed, which keeps it.
- iCloud sync starts within a second or two of a change, in iCloud Drive or in a synced folder, instead of on a 30-second timer. While files are uploading or downloading Atlas checks every 15 seconds; otherwise a check every 5 minutes catches anything missed.
- When two Macs write the same skill to iCloud at the same moment, Atlas keeps the newer copy and saves the other to Earlier Versions, instead of asking you to resolve it in Finder.
- **Remove from every Mac** is also offered when removing several skills at once, and **Undo** in History shares the skill again.
- Health fixes and script pinning work on copies that sync through iCloud; the change syncs to your other Macs.
- A synced skill deleted outside Atlas, such as in Finder, stays deleted: it's listed under **Removed from This Mac** with **Restore**, instead of downloading again on the next sync.
- Author avatars and GitHub profiles for skills from GitHub, cached on disk for a day. Turn them off in Settings.
- Syntax colouring for scripts in the Files tab and in diffs. Invisible characters that can disguise code, such as right-to-left overrides, show as visible markers.
- `atlas` command-line help for every command, `atlas --version`, and shell completions (`--generate-completion-script zsh|bash|fish`).
- Native SwiftUI app for macOS 14 Sonoma and later, universal for Apple silicon and Intel, with a
  core library (`AtlasCore`) that has no UI.
- Library of every skill on the Mac across 21 [supported agents](docs/AGENTS.md), with search, a Home
  dashboard of your library and recent skills, a skill inspector with skill dates, and live refresh
  through FSEvents when skill folders change. Custom agents and skill folders go in `agents.json`.
- **Multiple Versions**: finds copies of a skill that differ, including in supporting files.
- Skill identity by package fingerprint, resolved folder and source, so same-named skills from
  different authors stay separate. Fingerprints are SHA-256 over every file, link target and execute bit.
- Enabled and disabled states from Claude Code `enabledPlugins`, Codex `config.toml` and Gemini CLI
  `extension-enablement.json` and `settings.json`. Skills inside Gemini extensions are listed, and
  plugin caches are kept apart from active copies.
- Transparent installs from a folder or [Skills.sh](https://skills.sh): the review lists every file,
  flags hidden, executable and linked entries, and refuses a folder that changed after review. Installs
  are atomic and record a receipt. Discover also accepts a pasted Skills CLI command
  (`npx skills add …`), which Atlas reads without running.
- Health checks: SKILL.md format, broken references, risky scripts, prompt injection, broad
  permissions and package size, with findings you can open at the file and line. Health also lists
  skills with an update available. See the [security model](docs/SECURITY.md).
- Updates for skills installed from remote sources, with progress and a diff before replacing a copy.
- Removal to the Trash, one copy or several at once (⌘A, ⇧-click, ⌘-click, then Delete). For a
  symlink, Atlas moves the link and leaves its target. Cached plugin versions can be reviewed and
  moved to the Trash.
- Collections, inventory export, skill export, project lockfiles (`skills-atlas.lock.json`), and
  backup and restore of the skills Atlas installed.
- iCloud Drive sync of personal skills between Macs, with conflict detection.
- Activity: on request, counts of skill calls per model and project from local agent history. Prompts
  and message text are never stored.
- `atlas` command-line tool, built from source: `list`, `health`, `lock verify`, `lock write` and
  `export inventory`. See [docs/USAGE.md](docs/USAGE.md#command-line).
- Distribution: Developer ID signed and notarised DMG, Sparkle 2 updates from GitHub Releases
  (automatic checks only after you agree), and a Homebrew cask in `august-office/tap`.
- **Check Daily** on the Updates screen checks your skills for updates once a day while Atlas is open,
  and the sidebar shows how many have a newer version. It's off until you turn it on.

### Fixed

- The Home orb stops breathing while it can’t be seen: when the window is hidden, minimised, covered or on another Space, or when Home is scrolled past it. It picks up mid-breath when it’s back.
- Switching inspector tabs with ⌘1–⌘6 no longer animates the selection, and expanding sections no longer overshoots.
- Skills folders that are links (such as `~/.claude/skills` pointing into a dotfiles repository) and
  skills below a linked folder now appear. Each skills folder walks at most 20,000 folders.
- A SKILL.md whose frontmatter has a list or map as a key (`[a]: b`) no longer crashes Atlas, and
  frontmatter aliases can't expand without limit.
- `atlas lock` and project scans no longer rescan the personal library for every nested project folder.
- Folders Atlas can't read are reported instead of hiding their skills, and `atlas list` warnings name the file.
- Duplicating a skill with Windows line endings works, and `---` lines with trailing spaces count as frontmatter everywhere.
