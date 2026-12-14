<p align="center">
  <img src="assets/icon.svg" width="128" height="128" alt="">
</p>

<h1 align="center">Skills Atlas</h1>

<p align="center">
  <a href="https://github.com/August-Office/skills-atlas/releases/latest">Download</a> ·
  <a href="#install">Homebrew</a> ·
  <a href="docs/USAGE.md">Using Atlas</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

Skills Atlas shows which coding agents can read a skill on your Mac. Search for a skill, open its
`SKILL.md`, and compare the copies in your agent and project folders.

Atlas runs locally on macOS. It's free under the [MIT License](LICENSE) and has no accounts or telemetry.

## Features

- Browse the skill folders of 27 [supported agents](docs/AGENTS.md), including Claude Code, Codex,
  Grok Build, Gemini CLI, GitHub Copilot and OpenCode. The library refreshes when those folders change, and
  **Quick Find** (⌘F) searches it, and from any app once you set a shortcut.
- See who installed each skill, and filter the library by installer.
- Search [Skills.sh](https://skills.sh) from **Home** by name or topic, or paste a link to a skill. Skills you
  already have show as **Installed**.
- Review the files before installing a skill from Skills.sh, a GitHub link, a ZIP, a folder or a website that
  publishes skills. Atlas flags hidden and executable files and asks for another review if the folder changes.
  It also reads a pasted `npx skills add` command, without running it.
- Open **Compare Copies** to review differences in instructions and supporting files, or find copies Atlas couldn’t check.
  **Keep One Copy** keeps the version you choose and links the other agent folders to it.
- Check skills for risky scripts, prompt injection, broad permissions and broken `SKILL.md` files before you
  trust them. See the [security model](docs/SECURITY.md). **Fix…** tries each repair on a copy first,
  **Tidy Up** applies every safe fix in one review, and **Undo** reverses it.
- Check skills installed from GitHub, Skills.sh or the Skills CLI for updates. You see the diff before a copy
  is replaced, and Atlas backs up the old one.
- Send individual copies to the Trash. For a symlink, Atlas moves the link and leaves its target in place.
- Sync personal skills between Macs through iCloud Drive.
- Scan local agent history to see which skills and models appear in your sessions. After 30 days of history,
  Atlas lists personal skills with no use in 90 days.
- Connect Claude Code, Codex, Grok Build, Gemini CLI or Devin to Atlas over [MCP](docs/MCP.md), so agents can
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

  Build with Xcode 26 or Command Line Tools with Swift 6.2 and the macOS 26 SDK. Details in [docs/INSTALL.md](docs/INSTALL.md).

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
