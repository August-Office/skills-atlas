# Skills Atlas architecture and product audit

Reviewed the local `dev` tree at `238bd82` (0.2.0). The changes were merged into 0.4.0 on 2026-12-14, on top of the 0.3.0 and 0.4.0 work, and the full suite passed there (627 tests in 117 suites). The review follows a skill from discovery through comparison, review, replacement and backup. It covers the app, inventory, CLI and MCP readers of these results. It does not certify later branches, live agent behavior, remote downloads, iCloud conflict handling or distribution.

## What should the product guarantee?

A user should be able to answer three questions before changing a skill.

1. Which folders hold it, and which agents read each folder?
2. Which files have Atlas actually compared?
3. Which exact copy will change, and can I recover the one I have now?

A folder, the version of its contents and the agents that can see it are separate facts. Conflating them caused most of the defects below.

## Findings addressed in this change

| Priority | Observed behavior in 0.2.0 | Change and regression coverage |
|---|---|---|
| High | Copy to Project showed two fingerprints, then passed a Boolean. A later edit to the target could be replaced without review. | `SkillPlacement.swift` checks the source, destination and previous digest. `ProjectCopyTests` changes the source, destination project and a supporting file after review. |
| High | Project replacement moved the old folder aside and later deleted it. Its backup omitted Git metadata, recorded the incoming version and discarded the previous receipt. | Reject unrestorable targets. Use the update transaction, preserve the old version, receipt and lock snapshot, and pin backups of recorded local edits. Tests check Git metadata and backup contents. |
| High | The version counter invented a different version for every missing hash. Tidy Up independently skipped missing hashes when deciding whether all copies matched. | `PackageComparisonSummary` separates verified differences from incomplete coverage. `PackageComparisonSummaryTests` exercises a sparse oversized file, Health, cleanup, inventory and the matrix. |
| Medium | A shared folder got one vote per reader. Ties favored a hash, and the agent filter left invisible copies in the comparison. | Compute the result once per visible row using resolved folders. Mark all verified participants in a tie. Test a shared root, a link and two project scopes. |
| Medium | Saving a monorepo and a nested project assigned skills by sidebar order. The app discarded offline projects before the scan could report them. | Establish project boundaries before traversal. Pass all saved projects to the scan. `ProjectScopeTests` covers both orders and a similarly named sibling. |
| Medium | Reports had only a difference flag, so consumers could not distinguish incomplete comparisons from matches. | Preserve the Boolean for confirmed differences and add an optional count of unchecked copies. `FormatTests` checks both old and partial JSON shapes. |

## Starting from a clean design

Keep the native app, a local Swift core and a thin command adapter. The product needs file watching, Finder, Trash, bookmarks and local process integration. Changing the UI technology would leave the ownership and review errors intact. The durable boundary belongs between observing files and granting a particular write.

| Boundary | Responsibility | Status |
|---|---|---|
| Discovery | Emit folder observations, scope, agent reach, provenance and scan issues. A link remains a separately manageable path. | Existing scanner with explicit project boundaries. |
| Comparison | Derive verified versions, coverage and per-agent differences from observations. Count physical packages separately from access paths. | Implemented for the catalog and project matrix. |
| Review | Bind a proposed change to its source digest, destination and expected prior state. Unknown inputs cannot authorize replacement. | Implemented for direct copies and install plans. |
| Commit | Stage and validate, preserve recovery data, swap, verify the displaced folder and roll back on failure. | Project replacements now share the update transaction. |
| Presentation | Show facts, uncertainty and consequences consistently across SwiftUI, CLI, inventory and MCP. | Comparison results shared. Refresh and sync scheduling live in AtlasCoordination. |

## Follow-up implementation

| Priority | Implemented behavior | Evidence |
|---|---|---|
| Crash recovery | New installs and replacements record a pending change in the same atomic write as the previous receipts. Recovery checks identities and digests before keeping or advancing receipts. A mismatch preserves both folders for inspection. | `PackageRecoveryTests` reopens a temporary library twice at each of four write boundaries for both operations. It also checks changed staging contents and a stale writer. `RunnerTests` verifies that the CLI leaves live staging alone. |
| Scan completeness | A bounded project walk returns issues alongside scopes. The matrix and exports identify partial results. Lockfile generation and verification throw on incomplete scans. | `ScanCompletenessTests` covers an exact folder limit, truncation and an unreadable directory. The matrix was inspected with one unreadable subfolder. |
| One scan snapshot | One batch loads history, caches physical inventories and global installer records, applies local attribution per scope, saves changes once and groups once. | `ScanCompletenessTests` compares saved receipts, dates and attribution against single-scope scans. See timings below. |
| App state | Refresh generations discard stale results. Retired watchers cannot forward events after a reload. Sync requests coalesce and manual actions wait without polling. | `CoordinationTests` suspends a scan during project switches, retires a watcher during a reload and sends overlapping requests during a sync pass and its final reload. |

### Project scan timings

Run `ATLAS_PROJECT_BENCHMARK=1 ./scripts/test.sh --filter ProjectScanBenchmarks` on macOS. Each size uses a new temporary home, one project and one skill per scope. Cold means the first scan by that Library instance. Warm repeats it immediately. Filesystem caches were left alone. Values are single local debug runs in milliseconds, useful for checking the direction of change. They are not release performance targets.

| Scopes | Cold before | Cold after | Warm before | Warm after |
|---:|---:|---:|---:|---:|
| 1 | 11.9 | 4.8 | 6.3 | 2.3 |
| 10 | 37.1 | 12.8 | 30.3 | 10.7 |
| 100 | 352.9 | 134.4 | 307.4 | 107.4 |

### Regression review

`ReviewConsistencyTests` checks that a later read cannot authorize a stale history write, that replacement rejects a different folder with identical contents, and that cleanup preserves late edits to supporting files and Git metadata. Lockfile publication now checks both the project and the previously reviewed lockfile.

Overlapping refreshes now wait for publication. Scans distinguish an exact folder budget from truncation and report broken nested skill roots. Restart tests check linked receipts and verify that an invalid staging name prevents cleanup. The full local run passed 535 tests in 103 suites.

### Coverage limits

The recovery tests reconstruct the files left by process interruption. They do not simulate device power loss. An exit before the journal write or after its removal can leave an unreferenced hidden staging folder. Atlas leaves those folders alone because it cannot confirm ownership. Recovery covers the package and Atlas receipts. Separately maintained Skills CLI lock files and iCloud transfers have their own lifecycles. Sync scheduling was exercised with controlled events, without a live multi-Mac iCloud account.

## Product walkthrough

I ran the debug app against an isolated library with nine skills, four detected agents and conflicting copies of `code-review`. The app rendered both appearances and narrow windows. I also opened the project matrix with a separate Studio fixture and clicked the personal cell for `code-review`.

| Workflow | What got in the way | Change |
|---|---|---|
| First launch and discovery | The tour showed four agents. The same skill in All Skills showed three logos and “+14”. Many rows omitted all logos. | Rows now consistently show detected and user-added agents for the visible copies. The tour and Home already communicate the size of the library, so both remain. |
| Comparing projects | The comparison was buried in menus. Folder paths and fingerprints were available only on hover. | Saved projects expose Compare Projects in the sidebar. Selecting a populated cell shows each path, a Finder action, the fingerprint and which compatible agents Atlas detected. The picker retains all supported readers for project planning. |
| Choosing a version | Health offered consolidation before comparison. “Keep This” could overwrite several copies. | Health leads with Review Versions. Compare Versions precedes the replacement choices. The button count and the write use the same target selection. Keep One Copy stays available from the conflict menu when eligible. |
| Understanding uncertainty | An unchecked pair could appear as “Different files” in Versions. The file diff could claim equality after a truncated walk or omit an empty folder that changed the fingerprint. | Compare Copies includes unverified pairs. The inspector labels incomplete comparisons. The diff stops at inventory limits, propagates hash failures and displays added or removed empty folders. |
| Installing a skill | A critical finding filled the review area, hiding the destination. An unsuccessful review still allowed a new install. | The footer keeps the selected agents and project scope beside Install. Failed reviews can be retried. A disk-backed package must still match its preview. |

The most useful remaining usability check is a first-time user session. Ask someone to find a skill for one agent, explain which of two versions would change, then identify the install destination before confirming. The fixture establishes what the interface displays. It cannot establish comprehension or whether a specific agent actually loaded a skill.
