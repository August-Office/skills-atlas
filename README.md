<img src="assets/icon.svg" width="64" height="64" alt="">

# Skills Atlas

Skills Atlas is a native Mac app for the skills your coding agents read. It finds every `SKILL.md`
on your Mac, shows which agents load each copy, and tells you when copies have drifted apart.

It's free and open source under the [MIT License](LICENSE). It runs locally, has no account and no
telemetry.

## Features

- **One library for every agent.** Atlas reads the skill folders of 21 agents, including Claude Code,
  Codex, Cursor, Gemini CLI, GitHub Copilot and OpenCode. See [supported agents](docs/AGENTS.md).
- **Copies and versions.** Open a skill to see each folder it's in, which agents read that folder, and
  whether the copies differ. **Multiple versions** lists skills whose packages differ anywhere,
  including supporting files.
- **Transparent installs.** Install from a folder or from [Skills.sh](https://skills.sh). The review
  lists every file, flags hidden and executable files, and Atlas refuses to install if the folder
  changed after you reviewed it.
- **Safe removal.** Removed copies go to the Trash. Removing a linked copy moves the link, not its target.
- **iCloud sync.** Keep personal skills in step across your Macs through iCloud Drive.
- **Activity.** Count which models called a skill, from local Claude Code and Gemini CLI history,
  only when you ask.
- **Live.** Atlas watches skill folders and rescans when they change.

## Install

Requires macOS 14 Sonoma or later, on Apple silicon or Intel.

- **Download:** get the DMG from [Releases](https://github.com/teodorik/skills-atlas/releases), open it
  and drag Skills Atlas to Applications.
- **Homebrew:** `brew install --cask skills-atlas` once the cask is published. See [docs/INSTALL.md](docs/INSTALL.md).
- **Build from source:**

  ```sh
  git clone https://github.com/teodorik/skills-atlas.git
  cd skills-atlas
  ./scripts/build-app.sh
  open ".build/Skills Atlas.app"
  ```

  Xcode or the Command Line Tools with Swift 6 are enough. Details in [docs/INSTALL.md](docs/INSTALL.md).

Atlas can update itself through [Sparkle](https://sparkle-project.org). It asks before it checks for
updates automatically, and **Skills Atlas → Check for Updates…** checks on demand.

## Privacy

Atlas reads skill folders and agent settings on your Mac and keeps its own state in
`~/Library/Application Support/Skills Atlas`. It connects to the network only when you search or
download in Discover (Skills.sh), and to check for updates if you allow it. Activity scans read local
transcripts on request and never leave your Mac. Nothing is uploaded. See [docs/PRIVACY.md](docs/PRIVACY.md).

## Documentation

- [Install](docs/INSTALL.md) · [Using Atlas](docs/USAGE.md) · [Supported agents](docs/AGENTS.md) · [Privacy](docs/PRIVACY.md)
- [Architecture](docs/ARCHITECTURE.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md)
- [Contributing](CONTRIBUTING.md) · [Releasing](docs/RELEASING.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

Agent names and logos belong to their owners. Skills Atlas isn't affiliated with any of them.
