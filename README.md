<img src="assets/icon.svg" width="64" height="64" alt="">

# Skills Atlas

Skills Atlas shows which coding agents can read a skill on your Mac. Search for a skill, open its
`SKILL.md`, and compare the copies in your agent and project folders.

Atlas runs locally on macOS. It's free under the [MIT License](LICENSE) and has no accounts or telemetry.

## Features

- Browse the skill folders of 21 [supported agents](docs/AGENTS.md), including Claude Code, Codex,
  Cursor, Gemini CLI, GitHub Copilot and OpenCode. The library refreshes when those folders change.
- Open **Multiple Versions** to find copies that differ, even if only a supporting file changed.
- Review the files before installing a skill from a folder, a website that publishes skills, or [Skills.sh](https://skills.sh).
  Atlas flags hidden and executable files and asks for another review if the folder changes.
- Send individual copies to the Trash. For a symlink, Atlas moves the link and leaves its target in place.
- Sync personal skills between Macs through iCloud Drive.
- Scan local agent history to see which skills and models appear in your sessions.
- Check skills for risky scripts, prompt injection and broad permissions before you trust them.
  See the [security model](docs/SECURITY.md).
- Connect Claude Code, Codex, Cursor, Gemini CLI or Windsurf to Atlas over [MCP](docs/MCP.md), so agents can
  search your skills, read them and review a folder before installing it. The server only reads.
- Add [Atlas Check](docs/CHECK.md) to a repository: a GitHub Action that annotates pull requests with
  findings and can upload SARIF to code scanning.
- Run the same checks from scripts and CI with the `atlas` command-line tool, which ships inside the app.

## Install

Requires macOS 14 Sonoma or later, on Apple silicon or Intel.

- **Download:** get the DMG from [Releases](https://github.com/August-Office/skills-atlas/releases), open it
  and drag Skills Atlas to Applications.
- **Homebrew:** `brew install --cask august-office/tap/skills-atlas`. See [docs/INSTALL.md](docs/INSTALL.md).
- **Build from source:**

  ```sh
  git clone https://github.com/August-Office/skills-atlas.git
  cd skills-atlas
  ./scripts/build-app.sh
  open ".build/Skills Atlas.app"
  ```

  Xcode or the Command Line Tools with Swift 6 are enough. Details in [docs/INSTALL.md](docs/INSTALL.md).

Atlas can update itself through [Sparkle](https://sparkle-project.org). It asks before it checks for
updates automatically, and **Skills Atlas → Check for Updates…** checks on demand.

## Privacy

Atlas reads skill folders and agent settings on your Mac. Activity scans run locally when you ask.
You can keep the results between launches. Searching Skills.sh from Home sends your search there, remote installs
contact the source you choose, and iCloud sync uses your Apple Account. See [Privacy](docs/PRIVACY.md)
for storage and update settings.

## Documentation

- [Install](docs/INSTALL.md) · [Using Atlas](docs/USAGE.md) · [Supported agents](docs/AGENTS.md) · [Privacy](docs/PRIVACY.md)
- [Connect agents (MCP)](docs/MCP.md) · [Atlas Check](docs/CHECK.md)
- [Architecture](docs/ARCHITECTURE.md) · [Roadmap](docs/ROADMAP.md) · [Changelog](CHANGELOG.md)
- [Contributing](CONTRIBUTING.md) · [Code of conduct](CODE_OF_CONDUCT.md) · [Releasing](docs/RELEASING.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## Security

Please report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## Licence

Skills Atlas is released under the [MIT License](LICENSE). Bundled components keep their own licences,
listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Agent names and logos belong to their owners. Skills Atlas isn't affiliated with any of them.
