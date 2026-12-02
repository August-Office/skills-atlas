# Releasing

Releases are built by [`.github/workflows/release.yml`](../.github/workflows/release.yml) when a tag
`v<version>` is pushed. The workflow always creates a **draft**; nothing is public until the owner
publishes it.

## One-time setup

Do these once, in order. The release workflow checks every item it can and stops before building,
naming whatever is missing.

### 1. Sparkle update key

Every release must be signed for Sparkle, otherwise installed copies can't update. Follow
[packaging/sparkle/README.md](../packaging/sparkle/README.md) to generate the key pair, commit the
public key to `packaging/sparkle/public-ed-key.txt`, and keep the private key for the secret below.

### 2. Apple credentials

You need a paid Apple Developer Program membership.

- **Developer ID Application certificate.** Create it in Xcode (**Settings → Accounts → Manage
  Certificates → + → Developer ID Application**) or on
  [developer.apple.com](https://developer.apple.com/account/resources/certificates). Export it with
  its private key from Keychain Access as a `.p12` with a strong password.
- **App Store Connect API key** for notarisation: **App Store Connect → Users and Access →
  Integrations → App Store Connect API**, role **Developer**. Download `AuthKey_<KEY ID>.p8` (it can
  only be downloaded once) and note the key ID and the issuer ID shown above the list.

### 3. The `release` environment and its secrets

Create **Settings → Environments → release**. Under **Deployment branches and tags**, allow only tags
matching `v*`. If your plan allows it, add yourself as a **required reviewer** so every release run waits
for approval. GitHub offers required reviewers on private repositories only on paid plans.
Then add these environment secrets. The names must match exactly.

| Secret | Value |
|---|---|
| `SPARKLE_ED_PRIVATE_KEY` | Contents of the file written by `generate_keys -x`. Signs each update for Sparkle. |
| `DEVELOPER_ID_APPLICATION` | The identity name exactly as `security find-identity -v -p codesigning` prints it, e.g. `Developer ID Application: August Office (ABCDE12345)`. |
| `DEVELOPER_ID_CERTIFICATE_P12` | The exported `.p12`, base64-encoded: `base64 -i DeveloperID.p12 \| pbcopy`. |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | The `.p12` export password. |
| `APP_STORE_CONNECT_API_KEY_P8` | Full contents of `AuthKey_<KEY ID>.p8`, including the `BEGIN` and `END` lines. |
| `APP_STORE_CONNECT_KEY_ID` | The API key's ID (10 characters). |
| `APP_STORE_CONNECT_ISSUER_ID` | The issuer ID (a UUID). |
| `APPLE_TEAM_ID` | Optional. Your 10-character team ID; the build checks the identity belongs to it. |

All but `APPLE_TEAM_ID` are required for a stable release. CI on pull requests and pushes to main uses
none of them.

To try the pipeline before you have Apple credentials, set the repository **variable** (not secret)
`ALLOW_UNSIGNED_PRERELEASE` to `true` and tag a pre-release such as `v0.1.0-rc.1`. The workflow then
builds an ad-hoc signed draft marked **Unsigned pre-release**. It still needs the Sparkle key, and it
never applies to stable versions. Delete the variable once signing works.

Secrets reach tools only through environment variables or files in `$RUNNER_TEMP`, which the workflow
deletes at the end. The scripts never print them, and `set -x` is never used.

### 4. Homebrew tap

The public repository `August-Office/homebrew-tap` holds the cask in `Casks/`. See [Homebrew](#homebrew) below.

### 5. Repository settings for a public project

- **Settings → Code security → Private vulnerability reporting**: enable it. [SECURITY.md](../SECURITY.md)
  sends reporters there.
- **Settings → Rules**: protect `main` (require pull requests and the CI check) and add a tag ruleset
  so only maintainers can create `v*` tags.
- **Settings → Actions → General**: keep **Workflow permissions** at *Read repository contents*, and
  require approval for workflows from outside contributors.
- Fill in the contact address in [CODE_OF_CONDUCT.md](../CODE_OF_CONDUCT.md).

## Cutting a release

1. Update `VERSION` (semantic version, e.g. `0.2.0`; a suffix such as `0.2.0-beta.1` makes a pre-release)
   and `AtlasVersion.current` in `Sources/AtlasCore/AtlasVersion.swift` to match. A test fails when they differ.
2. In `CHANGELOG.md`, rename `## [Unreleased]` to `## [0.2.0] - YYYY-MM-DD` and start a new empty
   `## [Unreleased]` above it. The section becomes the release notes, the in-app update notes and the
   What's New sheet. If `ReleaseHighlights.all` in `Sources/AtlasCore/ReleaseNotes.swift` has an entry for this
   release, check its key is the version you're releasing.
3. Merge those changes to `main` through a pull request, wait for CI, then tag the merged commit:

   ```sh
   git fetch origin
   git tag -a v0.2.0 -m "Skills Atlas 0.2.0" origin/main
   git push origin v0.2.0
   ```

4. Approve the run in the `release` environment. The workflow checks the tag matches `VERSION` and
   is on `main`, checks the secrets, runs the tests, builds a universal app, signs and notarises it,
   verifies the signatures and stapled tickets, makes the DMG, generates `appcast.xml`, renders the
   Homebrew cask, and creates a draft release with:
   - `SkillsAtlas-<version>.dmg`
   - `SkillsAtlas.dmg`: the same file under a fixed name. `https://skillsatlas.app/download` links to it,
     so every release needs it
   - `appcast.xml`: the Sparkle feed, containing only this release
   - `skills-atlas.rb`: the cask with `version` and `sha256` filled in
   - `SHA256SUMS`
5. Review the draft: download the DMG, open it on a Mac that didn't build it, and check it launches
   without a Gatekeeper warning. Then **Publish**. Installed copies find the update through
   `https://github.com/August-Office/skills-atlas/releases/latest/download/appcast.xml`, which only resolves
   to published, non-pre-release releases. The repository must be public for the feed to be reachable.

The build number (`CFBundleVersion`) is the commit count of the tagged commit, so it always increases.
Sparkle compares build numbers, so the workflow refuses tags that aren't on `main`.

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
the ticket. `make-dmg.sh` signs, notarises and staples the DMG. Its window background is `packaging/dmg/background.tiff`; regenerate it with `./scripts/make-dmg-background.sh` after changing the horizon or the window size. Check the result with:

```sh
spctl --assess --type execute -vv ".build/Skills Atlas.app"
spctl --assess --type open --context context:primary-signature -vv .build/SkillsAtlas-*.dmg
```

## Homebrew

The workflow attaches a ready cask (`skills-atlas.rb`) to every release. It's generated from
[`packaging/homebrew/skills-atlas.rb`](../packaging/homebrew/skills-atlas.rb).

### August Office tap

After publishing each release:

```sh
gh release download v0.1.0 -R August-Office/skills-atlas -p skills-atlas.rb -D /tmp/cask
cp /tmp/cask/skills-atlas.rb <path to homebrew-tap>/Casks/skills-atlas.rb
cd <path to homebrew-tap>
brew style --fix Casks/skills-atlas.rb
brew audit --cask --online august-office/tap/skills-atlas
git commit -am "skills-atlas 0.1.0" && git push
brew install --cask august-office/tap/skills-atlas     # smoke test
```

People run `brew install --cask august-office/tap/skills-atlas` (see
[INSTALL.md](INSTALL.md#homebrew)). Because the cask sets
`auto_updates true`, installed copies update through Sparkle; the tap only needs to keep up for new
installs.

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

## Release commit in the app

A build of the commit tagged `v$VERSION` records that commit's SHA in `Info.plist` as
`AtlasReleaseCommit`, so **Add Atlas Check Workflow…** pins the action to the commit instead of the tag.
Set `RELEASE_COMMIT=<full 40-character lowercase SHA>` to override it; anything else fails the build.
Development builds leave the key out.
