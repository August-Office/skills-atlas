# Changelog

All notable changes to Skills Atlas are documented here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version lives in [`VERSION`](VERSION).

## [Unreleased]

First public release candidate (0.1.0).

### Added

- Select several skills (⌘A, ⇧-click, ⌘-click) and press Delete to remove them. In an agent view only that agent’s copies are removed; shared folders stay unless you opt in.
- Skill dates in Overview, progress during updates, and a review of cached plugin versions before moving them to Trash.
- Enabled and disabled states for Codex plugins and skills (`config.toml`) and Gemini CLI extensions
  (`extension-enablement.json` and `settings.json`). Skills inside Gemini extensions now appear in the library.
- Health lists skills with an update available after you check for updates.
- `atlas` command-line tool: `list`, `health`, `lock verify`, `lock write` and `export inventory`. See [docs/USAGE.md](docs/USAGE.md#command-line).

- Native macOS 14+ SwiftUI app with a core library (`AtlasCore`) that has no UI.
- Library of every skill on the Mac, with search, a Home dashboard, a skill inspector and a
  **Multiple versions** view of skills whose copies differ, including supporting files.
- Skill identity by package fingerprint, resolved folder and source, so same-named skills from
  different authors stay separate. Plugin caches are kept apart from active copies.
- Full-package SHA-256 fingerprints covering every file, link target and execute bit.
- Transparent installs: the review lists every file, flags hidden, executable and linked entries, and
  refuses to install a folder that changed after review. Installs are atomic and record a receipt.
- Discover: search and install from Skills.sh.
- Discover accepts a pasted Skills CLI command (`npx skills add owner/repo --skill … -a …`). Atlas
  reads it without running it and opens the usual review with the requested skills and agents.
- Removal to the Trash, including linked copies.
- iCloud Drive sync of personal skills between Macs, with conflict detection.
- Activity: counts of skill calls per model from local Claude Code and Gemini CLI history, on request.
- Live updates through FSEvents with relevance filtering.
- Extensible agent registry with 21 agents and their documented folders and scan depths;
  custom agents and skill folders in `agents.json`. See [docs/AGENTS.md](docs/AGENTS.md).
- Distribution: universal (arm64 + x86_64) app bundle, DMG, optional Developer ID signing and
  notarisation, Sparkle 2 updates from GitHub Releases (off until the person agrees), a release
  workflow that drafts GitHub releases, and a Homebrew cask template.
- Documentation: install, usage, privacy, supported agents, contributing, releasing, third-party notices.

### Changed

- Calmer, more consistent interface: spacing on a 4 pt grid with roomier page margins, medium-weight list titles, tighter display headings, a sidebar selection that slides between rows, hover fades, and one chevron size throughout.
- Large skill libraries open and refresh faster. Updates reads install history once when listing skills to check.

- Home opens with your library and recent skills. Library Tools groups the activity, update and health views.
- Skill listings show credited authors when available and label repository owners separately.
- Clarified the activity, install and update instructions in the app and its guides.

- The bundle identifier is now `com.augustoffice.SkillsAtlas` (was `com.skillsatlas.local` in
  development builds). Preferences from development builds, such as the chosen project and iCloud
  sync setting, aren't carried over.
- Licensed under the MIT License.

### Fixed

- Skills folders that are links (such as `~/.claude/skills` pointing into a dotfiles repository) and
  skills below a linked folder now appear. Each skills folder walks at most 20,000 folders.
- A SKILL.md whose frontmatter has a list or map as a key (`[a]: b`) no longer crashes Atlas, and
  frontmatter aliases can't expand without limit.
- `atlas lock` and project scans no longer rescan the personal library for every nested project folder.
- Folders Atlas can't read are reported instead of hiding their skills, and `atlas list` warnings name the file.
- Duplicating a skill with Windows line endings works, and `---` lines with trailing spaces count as frontmatter everywhere.
