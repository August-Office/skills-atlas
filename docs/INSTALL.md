# Installing Skills Atlas

Skills Atlas needs macOS 14 Sonoma or later. Release builds are universal, so they run natively on
Apple silicon and Intel Macs.

## Download the DMG

1. Download `SkillsAtlas-<version>.dmg` from [Releases](https://github.com/August-Office/skills-atlas/releases).
2. Open it and drag **Skills Atlas** onto **Applications**.
3. Open Skills Atlas from Applications.

Releases signed with a Developer ID and notarised by Apple open normally. If a release is marked
**Unsigned build**, macOS blocks the first launch: right-click the app, choose **Open**, then **Open**
again. Each release lists the DMG's SHA-256; check it with `shasum -a 256 SkillsAtlas-<version>.dmg`.

## Homebrew

Once the cask is published:

```sh
brew install --cask skills-atlas
```

Until then, install from the cask attached to each release:

```sh
curl -LO https://github.com/August-Office/skills-atlas/releases/latest/download/skills-atlas.rb
brew install --cask ./skills-atlas.rb
```

`brew uninstall --cask --zap skills-atlas` also removes Atlas's settings and install history. It never
touches your skills.

## Updates

Atlas uses [Sparkle](https://sparkle-project.org) to update itself from GitHub Releases. On the second
launch Sparkle asks whether to check for updates automatically; nothing is checked until you agree.
Choose **Skills Atlas → Check for Updates…** to check at any time. Every update is verified against
the EdDSA public key built into the app, and against the Developer ID signature on signed releases.

Homebrew installs update through Sparkle too (the cask sets `auto_updates true`), so `brew upgrade`
skips Atlas unless you pass `--greedy`.

## Build from source

You need macOS 14 or later and Swift 6: either Xcode 16 or later, or just the Command Line Tools
(`xcode-select --install`).

```sh
git clone https://github.com/August-Office/skills-atlas.git
cd skills-atlas
./scripts/build-app.sh          # builds and signs ".build/Skills Atlas.app"
open ".build/Skills Atlas.app"
```

The first build downloads [Yams](https://github.com/jpsim/Yams) and [Sparkle](https://github.com/sparkle-project/Sparkle).

`build-app.sh` builds arm64 and x86_64 separately and joins them with `lipo`. If your toolchain can't
cross-compile, it warns and builds for your Mac's architecture only. Useful variables:

| Variable | Effect |
|---|---|
| `ARCHS=arm64` | Build one architecture (faster). |
| `CONFIGURATION=debug` | Debug build for this Mac only. |
| `REQUIRE_UNIVERSAL=1` | Fail instead of falling back to a single architecture. |

Local builds are signed ad hoc, which is enough to run them on the Mac that built them. Builds from
source have updates switched off unless `packaging/sparkle/public-ed-key.txt` holds a key.

To make a DMG of your build: `./scripts/make-dmg.sh`.

## Uninstall

Quit Atlas and move it to the Trash. To remove its data as well, delete:

- `~/Library/Application Support/Skills Atlas` (install history, custom agents)
- `~/Library/Preferences/com.augustoffice.SkillsAtlas.plist`
- `~/Library/Caches/com.augustoffice.SkillsAtlas`

Your skills stay where they are. If you used iCloud sync, the shared bundles stay in
**iCloud Drive → Skills Atlas** until you delete them.
