# Privacy

You can use Skills Atlas without an account. Atlas collects no analytics, crash reports or telemetry.

## What Atlas reads on your Mac

- **Skill folders** of the [supported agents](AGENTS.md), and any project you open with
  **Choose Project…**. Atlas reads `SKILL.md` and supporting files to show them and to fingerprint packages.
- **Agent settings** that decide which skills load, such as Claude Code's plugin registry and
  `enabledPlugins`, and Skills CLI lock files.
- **Activity.** When you scan local history, Atlas reads agent session records on this Mac.
  By default the activity index stays in memory. **Keep Between Launches** saves counts and scan
  progress in `activity.json` in Atlas’s Application Support folder. Atlas keeps prompts and message text out of the index.

Atlas watches skill folders with FSEvents so the library stays current. It ignores unrelated files,
such as transcripts.

## What Atlas writes

- `~/Library/Application Support/Skills Atlas`: install history (`catalog.json`, with each install's
  date, source and fingerprint), a **History** log (`changes.json`, the last 100 changes Atlas made and enough data to undo them), `known-copies.json`, `read-roots.json` and `risky-notified.json` (which skill copies Atlas already knew about, which folders it reads, and which risky copies it notified you about), custom agents (`agents.json`), and `github-cache`: GitHub API replies
  with their ETags, so repeat requests can be answered with “not modified”. That includes author
  profiles (`/users/{name}`) when **Show Author Profiles From GitHub** is on.
- Preferences (`com.augustoffice.SkillsAtlas`): the open project, recently viewed skills, iCloud sync
  and update settings, whether to **Notify About Risky New Skills**, and **One Copy for All Agents**.
- macOS notification permission, only if you allow it when Atlas first needs to warn you about a newly seen risky skill. Notifications stay on this Mac; Atlas does not send them elsewhere.
- Skill folders when you save edits, install, update, restore, remove, sync, fix or tidy a copy. Removed copies go to the Trash.
  A multi-agent install writes one folder and symbolic links to it in the other agents' folders.
  Before Health fixes a skill, Atlas copies it to `Backups/Fixes` in its Application Support folder
  (owner-only, the last 30 kept). Manually reviewed items and trusted sources are kept in local preferences.
- An agent's MCP settings file, only when you choose **Connect** or **Disconnect** in Settings → MCP. Atlas
  changes one `skills-atlas` entry and keeps a backup in `Backups/MCP` in its Application Support folder.
  See [MCP](MCP.md). The server itself reads only and makes no network requests.
- `.github/workflows/skills-atlas-check.yml` in a project, only when you choose **Add Atlas Check Workflow…**.

When you choose **Check With Claude Code and Codex** on a skill, Atlas starts those agents for a moment in
an empty folder and asks which skills they loaded. It sends no prompt and no skill contents. Claude Code
starts with hooks and MCP servers off and saves no session. The agents use your own settings and may
contact their makers as they do whenever they start. Atlas keeps the answer until it quits.

The first time Settings → MCP opens or you check an agent in a launch, Atlas runs your login shell once, if `/etc/shells` lists
it, to read `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `GEMINI_CLI_HOME` and `XDG_CONFIG_HOME`. It also reads the paths and
arguments of your own running processes to tell whether an agent is open. After a change to skills,
Atlas reads them again to remind you which affected agents to restart. Neither is stored or sent.
**Switch to…** in that reminder only brings the app forward; Atlas never quits or signals another app.
The **Let Agents Read Skill Files** setting and the list of agents Atlas connected are kept in preferences.
- **iCloud Drive → Skills Atlas**, only after you turn on iCloud sync, and only for the skills you choose. Apple
  syncs that folder between your Macs under your Apple Account; Atlas has no server of its own. Each synced skill
  is one file holding the skill's files and, so your other Macs can install it the same way and say where a change
  came from: its folder path relative to your home folder, the agents that use it, the name of the Mac that last
  changed it (as set in **System Settings → General → Sharing**) and when. A skill removed from every Mac leaves a
  small marker with the Mac's name and the time, deleted after 30 days.

## When Atlas uses the network

| Action | Connects to | Sends |
|---|---|---|
| Search Skills.sh from Home, pick a topic, or choose **Show Popular Skills** | `skills.sh` | Your search text or topic. |
| **Review…** / install from Skills.sh | `skills.sh` | The skill's identifier |
| Choose a collection in **Featured Collections** | `api.github.com` | The collection's repository, to list its skills |
| Browse, review, check GitHub history, or check skills for updates (by hand, or daily once you turn on **Check Daily**) | GitHub or the Git host you choose | Repository and file requests. If you add a GitHub token, Atlas sends it only to `api.github.com`. |
| Opening a skill whose author is a GitHub account (turn off in Settings → Privacy & Security → **Show Author Profiles From GitHub**) | `api.github.com` and `avatars.githubusercontent.com` | The author's account name, at most once a day per author. The skill list never fetches profiles; it shows avatars Atlas already has. The profile and avatar are kept in `~/Library/Caches/Skills Atlas` and reused after a relaunch. Avatars are fetched without cookies or your GitHub token; if you add a token, it goes only to `api.github.com`. |
| **Check for Updates…**, or automatic checks once you allow them | `github.com` (release appcast and download) | A standard HTTP request; Sparkle's anonymous system profile is off |
| **Pin Script…** in Health | The script URL’s HTTPS host | A one-time request for the script, with no Atlas credentials or cookies. Health checks and the list of available fixes never request the script. |
| Checking a Developer ID program’s notarization in the app | Apple’s code-signing services, handled by macOS | macOS may look up a notarization ticket for the program’s signing hash. |
| Opening a link (documentation, a GitHub profile) | Your browser | Whatever your browser sends |

Skills.sh requests use an ephemeral session with no cookies, and Atlas refuses redirects away from
Skills.sh. Automatic update checks are off until you agree when Sparkle asks on the second launch;
you can change this in the update prompt or by deleting Atlas's preferences.

Builds from source have update checks switched off unless they're built with an update key.

## Reporting a problem

If you find Atlas sending data it shouldn't, please open an issue on
[GitHub](https://github.com/August-Office/skills-atlas/issues).
