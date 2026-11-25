# Releasing

Releases are built by [`.github/workflows/release.yml`](../.github/workflows/release.yml) when a tag
`v<version>` is pushed. The workflow always creates a **draft**; nothing is public until the owner
publishes it.

## One-time setup

### 1. Sparkle update key (required)

Every release must be signed for Sparkle, otherwise installed copies can't update. Follow
[packaging/sparkle/README.md](../packaging/sparkle/README.md) to generate the key pair, commit the
public key to `packaging/sparkle/public-ed-key.txt`, and store the private key as a secret. The release
workflow fails without both.

### 2. Repository secrets

Create these under **Settings → Environments → release** (recommended: limit the environment to
`v*` tags and require your approval) or as repository secrets. None are needed for CI on pull requests.

| Secret | Required | What it is |
|---|---|---|
| `SPARKLE_ED_PRIVATE_KEY` | Yes | Output of `generate_keys -x`. Signs the DMG for Sparkle. |
| `DEVELOPER_ID_APPLICATION` | For signing | The identity name, e.g. `Developer ID Application: Jane Doe (ABCDE12345)`. Leaving it unset produces an ad-hoc signed draft with a warning. |
| `DEVELOPER_ID_CERTIFICATE_P12` | For signing | The Developer ID Application certificate and private key, exported as `.p12` and base64-encoded: `base64 -i cert.p12 \| pbcopy`. |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | For signing | The `.p12` export password. |
| `APPLE_TEAM_ID` | Optional | Ten-character team ID. The build checks the identity belongs to it. |
| `APP_STORE_CONNECT_API_KEY_P8` | For notarisation | Contents of the App Store Connect API key (`AuthKey_XXXX.p8`, role **Developer**). |
| `APP_STORE_CONNECT_KEY_ID` | For notarisation | The key's ID. |
| `APP_STORE_CONNECT_ISSUER_ID` | For notarisation | The issuer ID shown above the keys list. |

A Developer ID certificate needs a paid Apple Developer Program membership. Create it in Xcode
(**Settings → Accounts → Manage Certificates → + → Developer ID Application**) or on
[developer.apple.com](https://developer.apple.com/account/resources/certificates).

Secrets are only ever passed to tools through environment variables or files in `$RUNNER_TEMP`, which
the workflow deletes at the end. The scripts never print them, and `set -x` is never used.

## Cutting a release

1. Update `VERSION` (semantic version, e.g. `0.2.0`; a suffix such as `0.2.0-beta.1` makes a pre-release).
2. In `CHANGELOG.md`, rename `## [Unreleased]` to `## [0.2.0] - YYYY-MM-DD` and start a new empty
   `## [Unreleased]` above it. The section becomes the release notes and the in-app update notes.
3. Commit, then tag and push:

   ```sh
   git tag v0.2.0
   git push origin main v0.2.0
   ```

4. The workflow checks the tag matches `VERSION`, runs the tests, builds a universal app, signs and
   notarises it (when the secrets exist), makes the DMG, generates `appcast.xml`, renders the Homebrew
   cask, and creates a draft release with:
   - `SkillsAtlas-<version>.dmg`
   - `appcast.xml`: the Sparkle feed, containing only this release
   - `skills-atlas.rb`: the cask with `version` and `sha256` filled in
   - `SHA256SUMS`
5. Review the draft, then **Publish**. Installed copies find the update through
   `https://github.com/August-Office/skills-atlas/releases/latest/download/appcast.xml`, which only resolves
   to published, non-pre-release releases. The repository must be public for the feed to be reachable.

The build number (`CFBundleVersion`) is the commit count of the tagged commit, so it always increases.
Sparkle compares build numbers, so never release from a branch with fewer commits than the last release.

## Building a release locally

Everything the workflow does can run on a Mac with your own credentials:

```sh
export DEVELOPER_ID_APPLICATION="Developer ID Application: Jane Doe (ABCDE12345)"
xcrun notarytool store-credentials skills-atlas      # once; stored in your keychain
export NOTARY_KEYCHAIN_PROFILE=skills-atlas
REQUIRE_UNIVERSAL=1 REQUIRE_UPDATE_KEY=1 ./scripts/build-app.sh
./scripts/make-dmg.sh
```

`build-app.sh` signs Sparkle's helpers inside out, signs the app with the hardened runtime and
[`packaging/SkillsAtlas.entitlements`](../packaging/SkillsAtlas.entitlements), notarises it and staples
the ticket. `make-dmg.sh` signs, notarises and staples the DMG. Check the result with:

```sh
spctl --assess --type execute -vv ".build/Skills Atlas.app"
spctl --assess --type open --context context:primary-signature -vv .build/SkillsAtlas-*.dmg
```

## Homebrew

The workflow attaches a ready cask (`skills-atlas.rb`) to every release. It's generated from
[`packaging/homebrew/skills-atlas.rb`](../packaging/homebrew/skills-atlas.rb).

### Personal tap (available immediately)

1. Create a public repository named `homebrew-tap` under the August Office organization.
2. Copy the release's `skills-atlas.rb` to `Casks/skills-atlas.rb` in it and push.
3. People install with `brew install --cask august-office/tap/skills-atlas`.

Update the file for each release, by hand or with a workflow in the tap that downloads the cask from
the latest release.

### homebrew/cask (official)

The official repository only accepts apps that meet its
[Acceptable Casks](https://docs.brew.sh/Acceptable-Casks) policy. Check the current text before
submitting; at the time of writing the main requirements are:

- **Notability.** For a GitHub-hosted project, roughly 30 forks, 30 watchers or 75 stars. If the
  author submits their own app, the bar is higher (about three times as much).
- **Signed and notarised.** Homebrew is phasing out casks that fail Gatekeeper, so release with a
  Developer ID and notarisation first.
- **Stable, public releases** downloadable without login, and a public repository.

To submit:

```sh
brew tap --force homebrew/cask
cp skills-atlas.rb "$(brew --repository homebrew/cask)/Casks/s/skills-atlas.rb"
brew audit --cask --new --online skills-atlas
brew style --fix skills-atlas
brew install --cask skills-atlas && brew uninstall --cask --zap skills-atlas
```

Then open a pull request to [Homebrew/homebrew-cask](https://github.com/Homebrew/homebrew-cask) following
its contributing guide. Once accepted, Homebrew's autobump bot follows new releases through the
cask's `livecheck` (the Sparkle appcast), so further updates need no pull requests.
