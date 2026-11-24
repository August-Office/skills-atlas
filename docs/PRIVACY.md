# Privacy

Skills Atlas is local-first. It has no account, no analytics, no crash reporting and no telemetry.
Nothing about your skills, projects or usage is uploaded anywhere.

## What Atlas reads on your Mac

- **Skill folders** of the [supported agents](AGENTS.md), and any project you open with
  **Choose Project…**. Atlas reads `SKILL.md` and supporting files to show them and to fingerprint packages.
- **Agent settings** that decide which skills load, such as Claude Code's plugin registry and
  `enabledPlugins`, and Skills CLI lock files.
- **Activity, only when you ask.** **Activity → Scan Local History** reads recent local Claude Code or
  Gemini CLI transcripts to count skill calls. The summary stays in memory and is discarded when you
  clear it or quit. Transcripts are never copied, stored or sent.

Atlas watches skill folders with FSEvents so the library stays current. It ignores unrelated files,
such as transcripts.

## What Atlas writes

- `~/Library/Application Support/Skills Atlas`: install history (`catalog.json`, with each install's
  date, source and fingerprint) and custom agents (`agents.json`).
- Preferences (`io.github.teodorik.SkillsAtlas`): the open project, recently viewed skills, iCloud sync
  and update settings.
- Skill folders, only when you install, remove, or sync a skill. Removed copies go to the Trash.
- **iCloud Drive → Skills Atlas**, only after you turn on iCloud sync. Apple syncs that folder between
  your Macs under your Apple Account; Atlas has no server of its own.

## When Atlas uses the network

Only for actions you take:

| Action | Connects to | Sends |
|---|---|---|
| Search or browse **Discover** | `skills.sh` | Your search text |
| **Review…** / install from Discover | `skills.sh` | The skill's identifier |
| **Check for Updates…**, or automatic checks once you allow them | `github.com` (release appcast and download) | A standard HTTP request; Sparkle's anonymous system profile is off |
| Opening a link (documentation, a GitHub profile) | Your browser | Whatever your browser sends |

Discover requests use an ephemeral session with no cookies, and Atlas refuses redirects away from
Skills.sh. Automatic update checks are off until you agree when Sparkle asks on the second launch;
you can change this in the update prompt or by deleting Atlas's preferences.

Builds from source have update checks switched off unless they're built with an update key.

## Reporting a problem

If you find Atlas sending data it shouldn't, please open an issue on
[GitHub](https://github.com/teodorik/skills-atlas/issues).
