# Contributing to Skills Atlas

We welcome bug reports, new agent definitions, fixes and documentation. For a large change, open an
issue first so we can agree on the approach before you start coding.

By contributing you agree your work is released under the [MIT License](LICENSE), and to follow the
[code of conduct](CODE_OF_CONDUCT.md).

## Build and run

Build with Xcode 26 or Command Line Tools that include Swift 6.2 and the macOS 26 SDK. The app runs on macOS 14 or later.

```sh
./scripts/build-app.sh            # universal release build in ".build/Skills Atlas.app"
ARCHS=arm64 ./scripts/build-app.sh   # one architecture, faster
CONFIGURATION=debug ./scripts/build-app.sh
open ".build/Skills Atlas.app"
```

`swift run SkillsAtlas` also works for quick UI checks, but it runs outside an app bundle, so updates
are disabled and some macOS behaviour (icons, Dock) differs. See [docs/INSTALL.md](docs/INSTALL.md).

## Test

```sh
./scripts/test.sh                       # all AtlasCore tests
./scripts/test.sh --filter Registry     # a subset; arguments go to `swift test`
ATLAS_BENCHMARK=1 ./scripts/test.sh -c release --filter Benchmarks   # scans your real library, read-only
```

Always use `scripts/test.sh` rather than `swift test`. Some Command Line Tools releases ship
`Testing.framework` without the `_Testing_Foundation` module, so `import Testing` fails with
"no such module". When Xcode isn't selected, the script points the compiler at the CLT frameworks and
disables that cross-import overlay. With Xcode selected it runs plain `swift test`.

Tests use the Swift Testing framework and temporary home folders (`TestHome`); they never touch your
real skills. CI (`.github/workflows/ci.yml`) runs the tests, checks `docs/AGENTS.md`, builds the
universal app and makes a DMG.

UI changes also get a screenshot check: `./scripts/snapshots.sh` compares the screens with
`Tests/Snapshots`, and `./scripts/snapshots.sh --record` refreshes them after a change you meant to make.
It uses a fixture library, never your own skills. See the "Screenshot checks" section of
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Code style

- Swift 6 language mode with strict concurrency. Filesystem work belongs in `AtlasCore`, inside the
  `Library` actor, never on the main thread. UI state lives in `@MainActor @Observable` models.
- `AtlasCore` has no UI and no update code. Keep new dependencies out of it unless they're essential.
- Follow the surrounding code: four-space indentation, early `guard` returns, small types, `///` doc
  comments on anything non-obvious. No force unwraps on data from disk or the network.
- Errors shown to people say what happened and what to do next (`AtlasError`, `ScanIssue`).
- Interface text uses Title Case for commands and plain, short sentences.
- Add or update tests for behaviour changes. Read-only by default: Atlas never modifies a skill
  without an explicit action and review.

## Adding or changing an agent

Agent support is data in [`Sources/AtlasCore/AgentRegistry.swift`](Sources/AtlasCore/AgentRegistry.swift).

1. **Find sources first.** Every folder and depth must come from the vendor's documentation or source
   code. Record the links and what they say in
   [docs/research/agent-directories.md](docs/research/agent-directories.md).
2. **Add a definition** to `AgentRegistry.builtIn`, and a static `Agent` constant. The identifier is
   stored in install receipts, so never rename an existing one.
   - `globalRoots` and `projectRoots` with the exact `depth` the agent scans. Where the vendor doesn't
     document recursion, use depth 1 (`<name>/SKILL.md`).
   - `personalInstall` and `projectInstall`: where Atlas installs a copy for this agent.
   - `detection`: config folders or app bundles that show the agent is installed.
   - `support`: `.verified` only when documented and checked; otherwise `.experimental`.
   - `documentation`: the vendor's skills page.
3. **Add a logo** (optional) to `Sources/SkillsAtlas/AgentLogos` with its source and licence in
   `SOURCES.md`.
4. **Test** the depth and root rules in `Tests/AtlasCoreTests/RegistryTests.swift`.
5. **Regenerate the docs:** `ATLAS_WRITE_AGENT_DOCS=1 ./scripts/test.sh --filter AgentMatrix`, and
   commit the updated `docs/AGENTS.md`. CI fails if it's stale.

## Pull requests

- Keep each pull request focused, and describe what you checked (tests, a real library, the running app).
- Add a line under `## [Unreleased]` in [CHANGELOG.md](CHANGELOG.md) for anything people will notice.
- Report security problems privately, as described in [SECURITY.md](SECURITY.md), rather than in an issue.
