# Architecture

Skills Atlas is a Swift package with two targets:

- **AtlasCore**: a library with no UI. It does discovery, identity, package inspection, installation, removal, iCloud sync, activity reading and file watching. Every filesystem operation runs inside the `Library` actor, off the main thread.
- **SkillsAtlas**: the SwiftUI app. `LibraryModel` (`@MainActor`, `@Observable`) owns app state and calls into `Library`.

Dependencies: [Yams](https://github.com/jpsim/Yams) for YAML frontmatter, plus Apple frameworks (CryptoKit, CoreServices/FSEvents, Charts).

## Core modules

| File | Responsibility |
|---|---|
| `Discovery.swift` | Where each agent looks for skills: skill roots, install folders, which agents read which folder, Claude plugin registry and `enabledPlugins`, Skills CLI lock files, watch targets. |
| `Library.swift` | The `Library` actor: scans, install, remove (to Trash), install history (`catalog.json`). |
| `Skill.swift` | Model types: `Agent`, `SkillManifest`, `SkillLocation`, `Skill`, `SkillAvailability`, `ScanIssue`. |
| `SkillIdentity.swift` | Groups copies into skills (`SkillGrouping`) and normalises sources (`Provenance`). |
| `PackageInventory.swift` | Walks a package once for preview, fingerprinting and install. `FingerprintCache` reuses content hashes while file metadata is unchanged. |
| `FileWatcher.swift` | FSEvents stream with an `EventFilter` that reports only relevant changes. |
| `Activity.swift` | Reads local Claude Code and Gemini CLI transcripts for skill calls. |
| `SkillsDirectory.swift` | skills.sh search and download. |
| `CloudSkill.swift` | iCloud Drive sync bundles. |
| `Projects/ProjectStore.swift` | Saved projects (`projects.json`), availability of their folders, migration of the old single-project setting. |
| `Projects/ProjectScan.swift` | Monorepo scopes and `scan(projects:)`, which tags each copy with its project and scope. |
| `Projects/AvailabilityMatrix.swift` | Skill × agent × scope presence, fingerprints and differences. |
| `Projects/SkillPlacement.swift` | `copySkill`, `InstallPlan` and `execute`: every multi-install goes through the install pipeline with conflict detection and backups. |
| `Portability/` | `BackupStore`, collections, collection export/import, inventory and skill export, project lockfiles, library backups, and the `ditto`/`zipinfo` archive helpers. |

## Skill identity

A name is not an identity, because two authors can publish skills with the same name. Copies with the same name belong to one skill when any of these hold:

1. their package fingerprints match (identical content),
2. they resolve to the same folder (a link and its target),
3. they come from the same known source: `github.com/owner/repo` from an Atlas receipt or a Skills CLI lock file, or `plugin:name@marketplace`.

Copies with no known source join the name's only attributed group. When two or more distinct sources share a name, the groups stay separate. Their IDs become `name@source`, and an unattributed copy that matches neither gets `name@local-<fingerprint prefix>`.

Plugin-cache copies never decide identity. A cache copy joins an active skill only when its content or source matches. The rest of a name's cache copies form a single cache-only entry, which the library keeps out of version comparisons.

## Package fingerprints

`sha256:` over a canonical listing of every entry in path order. Each line has:

- the entry kind,
- its NFC-normalised path,
- for files: the execute bit and a SHA-256 of the contents,
- for links: the link target.

Timestamps and owners are not included. `.git`, `.DS_Store` and `__MACOSX` are excluded everywhere: from preview, fingerprint and install. Other hidden files are included and flagged.

The fingerprint answers three questions:

- Are two copies identical?
- Has an installed copy changed since Atlas installed it? (`installedFingerprint` vs `fingerprint`)
- Did a reviewed folder change before install? (`reviewedFingerprint`)

Limits are 10,000 entries and 128 MB. Past either limit the fingerprint is `nil`, a `ScanIssue` explains why, and Atlas refuses to install the package.

## Installation

1. The person reviews a `PackageInventory`. It lists every file, including hidden and executable files, links, and anything excluded.
2. Atlas copies the source into a hidden staging folder next to the destination and removes the excluded names.
3. It rejects links and special files, then fingerprints the staged copy. If the fingerprint differs from the reviewed one, it refuses.
4. It records a receipt (date, source, fingerprint), then publishes the staged folder with `renamex_np(RENAME_EXCL)`. The rename is atomic and never replaces an existing folder. If the rename fails, Atlas rolls the receipt back.

`installTargets(for:project:)` picks the fewest install folders that cover a set of agents. It also reports any unrequested agents that read the same folder.

## Availability

Atlas reports only what it can check:

- `available`: in a folder the agent scans.
- `enabled` / `disabled`: a Claude plugin listed in `enabledPlugins`.
- `cached`: a plugin cache entry.
- `unknown`: anything else.

Observed use comes from activity reports and is never inferred from presence.

## File watching

After each scan, `LibraryModel` watches the skills roots, discovery's settings, plugin and lock files, and the real folders behind linked skills. The stream uses file-level FSEvents coalesced at 0.75 s. `EventFilter` drops unrelated changes such as transcripts under `~/.claude`.

Missing roots are watched through their nearest existing ancestor below the home folder. The home folder itself is never watched. Paths are canonicalised with `realpath` because FSEvents reports `/private/var` where Foundation's `resolvingSymlinksInPath` returns `/var`.

## Performance baseline

Measured on 2026-11-24 with `ATLAS_BENCHMARK=1 ./scripts/test.sh -c release --filter Benchmarks`, on a real library of 295 skills and 597 copies, including the Codex plugin cache:

| Scan | Time |
|---|---|
| Cold (empty fingerprint cache) | 0.80 s |
| Warm | 0.45 s |

Warm scans reuse cached content hashes, so the remaining 0.45 s is file walking, `SKILL.md` reads, YAML parsing and grouping. The split between them hasn't been profiled yet.

## Projects

Projects are saved in `<state>/projects.json` (`version`, `projects`, `legacyMigrated`). The core never reads `UserDefaults`; the app passes its old `projectFolder` value to `migrateLegacyProjectFolder(_:)` once.

A project folder may contain nested scopes: folders up to four levels down that have their own agent skill folders, such as `packages/web/.claude/skills`. The walk skips hidden folders, links, skill packages, and dependency or build folders (`node_modules`, `build`, `dist`, `target`, `Pods`, …).

`scan(projects:)` scans the personal library once and each scope of each available project with `scan(project:)`, de-duplicates copies by path, and regroups them. The only change to the model is `SkillLocation.projectID` (a `UUID?`, nil for personal copies and single-project scans); the finer scope (`LibraryScope.project(id, subpath:)`) lives in `ProjectCatalog`.

## Plans, copies and backups

Collections, collection imports and restores produce an `InstallPlan`. Each item names the source folder and fingerprint (previewable with `inventory(folder:)`), the agent, the destination, and one action:

- `install`: nothing at the destination.
- `alreadyPresent`: an identical copy is there. Skipped.
- `conflict`: a different copy is there. `existingIsModified` says whether it changed since Atlas installed it. Replaced only when the person passes the item's id in `replacing`.
- `unavailable`: with the reason.

Planning writes nothing. `execute` installs each item through the normal pipeline (stage, validate, fingerprint check, receipt, `RENAME_EXCL`). To replace, Atlas checks the existing copy still has the fingerprint from the plan, copies it into `<state>/backups/<timestamp> <name> <id>/` with a `backup.json`, moves it aside, installs, and puts it back if the install fails.

## File formats

All JSON is UTF-8, pretty-printed with sorted keys, dates in ISO 8601. Each file carries a format name and version; Atlas refuses versions it doesn't know.

### `skills-atlas.lock.json` (in a project folder)

```json
{
  "generator" : "Skills Atlas",
  "lockfileVersion" : 1,
  "skills" : [
    {
      "agents" : ["claude", "cursor", "copilot"],
      "fingerprint" : "sha256:…",
      "name" : "review",
      "path" : ".claude/skills/review",
      "source" : "github.com/owner/repo",
      "version" : "1.2"
    }
  ]
}
```

`path` is relative to the project and must stay inside it. `source`, `fingerprint` and `version` may be null. There are no timestamps, so the file changes only when skills change. `verifyLockfile` reports each entry as `matches`, `missing`, `modified`, `unexpected` (present but not listed) or `unverified` (no fingerprint). Atlas writes this file only through `writeLockfile`.

The Skills CLI's `skills-lock.json` is read, never written. Its hashes are git tree hashes, which can't be compared with package fingerprints, so Atlas only checks that each listed skill exists in `.agents/skills`.

### `.atlascollection` and `.atlascollection.zip`

```json
{
  "exportedAt" : "2026-11-24T10:00:00Z",
  "format" : "skills-atlas.collection",
  "items" : [
    { "fingerprint" : "sha256:…", "name" : "review", "package" : "packages/01-review",
      "provenance" : "github.com/owner/repo", "version" : "1.2" }
  ],
  "name" : "Web starter",
  "summary" : "…",
  "version" : 1
}
```

A bare `.atlascollection` has no `package` fields; import resolves items to copies on the Mac by fingerprint, then source. The zip holds one folder with `collection.atlascollection` and `packages/<nn>-<name>/`. Import rejects archive entries with absolute paths, `..` or links, archives over 512 MB (1 GB expanded), package paths outside `packages/`, and any package whose fingerprint or `SKILL.md` name differs from the manifest. Local folder paths are never exported.

### Library backup (`Skills Atlas Backup <date>.zip`)

One folder with `manifest.json` (`format: "skills-atlas.backup"`, `version`, `createdAt`, `entries`, `skipped`) and `packages/<nnn>-<name>/`. Each entry records the original path, agent and project (so the restore goes back through the install pipeline), the receipt's source and fingerprint, the backed-up fingerprint and whether the copy had local edits. Only copies with an Atlas install receipt whose folder identity still matches are included.

### Inventory export

`<name>.json` (`format: "skills-atlas.inventory"`) and `<name>.md`: agents, projects with their scopes, and every skill with its copies (path, scope, project, agents, version, fingerprints, local edits, link, source). Never file contents.
