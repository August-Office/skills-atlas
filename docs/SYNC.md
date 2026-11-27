# Sync between Macs: options and recommendation

Status: investigation, 2026-11-24. No networked code was added for this. Atlas stays local-first: no accounts, no Atlas servers, and nothing private is uploaded or synced unless the person turns it on for a specific skill.

## What a sync option has to get right

1. **Explicit consent per skill.** A private skill never leaves the Mac because of a default.
2. **No silent overwrites.** If two Macs edit the same skill, both versions survive and the person chooses.
3. **Whole packages.** `SKILL.md` and its supporting files move together, or not at all.
4. **Reviewable.** Anything that arrives can be previewed (`PackageInventory`) before it's used.
5. **No credentials in Atlas.** Atlas must not store tokens for someone else's service.

## Options

### A. iCloud Drive bundles (exists: `CloudSkill.swift`)

Receipts are keyed by skill name; first-format receipts are kept apart (`iCloudFirstFormat`) until their files move. Each synced skill is one `<name>.atlasskill` file in `iCloud Drive/Skills Atlas/Skills/`, whichever agents use it. A single file means iCloud delivers the manifest and every supporting file together. The file also records the skill's folder (relative to the home folder), the agents that used it and which Mac last changed it, so a new Mac installs it the same way and a conflict can say where the other change came from. The digest covers the files only. (The first format, `<agent>--<name>.atlasskill` in the folder's root, synced one skill once per agent and let the copies drift apart; Atlas moves those files on the first sync. See `ICloudSync.swift`.) Atlas keeps a receipt with the last-synced digest per skill and does a three-way comparison (local, remote, receipt): it applies whichever side changed and refuses when both changed ("Atlas kept both").

| | |
|---|---|
| Consent | Per skill (`addToICloud`). Nothing syncs by default. |
| Conflicts | Detected by digest; both copies kept. |
| Setup | None beyond iCloud Drive. |
| Limits | Apple devices signed into the same Apple Account only. No history: the previous version is gone once replaced. Can't share with a team. 32 MB per skill. |
| Visibility | The person can't easily see or diff what's in iCloud. |

When a pass runs: when the iCloud folder changes (FSEvents on `iCloud Drive/Skills Atlas`; iCloud writes downloaded files there like any other process), after a rescan caused by a change in a synced folder, when the app becomes active, every 15 seconds while uploads or downloads are pending (iCloud can finish an upload without touching the file), and otherwise every 5 minutes. A request during a pass queues one more pass. Atlas has no iCloud container entitlement, so `NSMetadataQuery`'s ubiquitous scopes can't see this folder; FSEvents can. Most passes return from a cache keyed on the folders' file metadata without reading any skill, and a pass that does run skips each skill whose iCloud file, receipt and folder look the same as when it last synced.

Behaviour on each pass, per synced skill (2026-11-27):

- **Only iCloud changed:** this Mac's copy is saved to Earlier Versions (reason "Before iCloud Change"), then replaced. If it can't be backed up, nothing is replaced.
- **Only this Mac changed:** the local copy is uploaded.
- **Both changed:** nothing is touched. The skill is reported as a conflict, and the Resolve sheet compares the two and keeps one. Either choice saves the other side to Earlier Versions on this Mac, and fails if either copy changed after the comparison.
- **Removed from every Mac:** the Mac that removes it deletes the iCloud file and writes `Skills/<name>.removed` with the digest it removed. Another Mac moves its copy (and links to it) to the Trash only while it still has that digest; a copy changed there is kept and stops syncing. Every Mac then keeps the name out of automatic sharing, and adding it by hand removes the marker. Markers are deleted after 30 days; a Mac that comes back later sees the skill gone and simply stops syncing it. Undo in History shares the folder again, which deletes the marker before other Macs act on it.
- **Choosing what syncs:** the person checks skills in a list. Unchecked skills that aren't synced are kept out of automatic sharing (`iCloudStopped`); unchecking a synced one removes it from iCloud. Automatic sharing skips folders nested inside another skills folder.
- **The local folder is gone:** a skill that synced here before is marked removed from this Mac and isn't downloaded again; Restore reinstalls it at its old path. Only a skill new to this Mac is installed automatically.

### B. A user-owned Git repository (proposed, uses what this change added)

The person keeps a Git repository of skills (GitHub, GitLab, self-hosted, or a local bare repo). Atlas never runs Git or holds credentials. Instead:

- **Out:** export a collection (`exportCollection(bundlePackages: true)`, or `exportSkill(format: .folder)`) into the local clone. The person commits and pushes with their own tools.
- **In:** the person pulls, then imports the collection (`prepareCollectionImport`), reviews the plan, and applies it. Fingerprints are checked on import.
- **Projects:** `skills-atlas.lock.json` (committed in each project) records which skills a project expects; `verifyLockfile` reports drift after a pull.

| | |
|---|---|
| Consent | Total: the person picks what to export and runs `git push` themselves. |
| Conflicts | Git's own merge for the repo, plus Atlas's conflict plan (`SkillConflictError`, backups) when applying. |
| Setup | A repository and a clone. Familiar to the developers who use agent skills. |
| Strengths | Full history and diffs, works across platforms and with teammates, code review on skill changes, no Atlas credentials. |
| Limits | Manual steps. A later Atlas version could watch the clone and offer "import changes" without ever running `git`. |

### C. Plain shared folders (Dropbox, iCloud Drive, Syncthing, a NAS) as custom skill folders

Settings → custom skill folders (`AgentSettings.customDirectories`) can point agents at any folder, including one a sync service manages. Atlas scans it like any other root.

| | |
|---|---|
| Consent | The person chooses which folder and which agents read it. |
| Conflicts | Left to the sync service, which works file by file. A half-synced skill (new `SKILL.md`, old scripts) can be loaded by an agent mid-sync. Conflict copies (`SKILL (conflicted copy).md`) appear as stray files. |
| Setup | Easy if the service is already installed. |
| Limits | Not transactional: agents read the folder directly, so they can see partial states. A custom folder tells Atlas where to look; the agent must also read that folder, through its own settings or a link from one of its documented folders. |

## Recommendation

1. **Keep iCloud Drive bundles (A) as the zero-setup option** for one person with several Macs. It already meets every requirement above. Add history later by keeping the previous bundle in `BackupStore` before applying a remote change.
2. **Make the user-owned Git repository (B) the recommended path for teams and for anyone who wants history.** It needs no network code in Atlas: it's built entirely on collection export/import, review plans and lockfiles, which exist now. The next step is UI: "Export to folder…" remembering a repository clone, and "Check folder for changes" that diffs fingerprints against the last import.
3. **Support shared folders (C) but don't promote them as sync.** They are fine as a read-only distribution point (a team drops vetted skills in a shared folder). Writing to them through a file-by-file sync service isn't transactional, so Atlas should keep installing into agent folders, not into synced folders.

Atlas should not run `git` or talk to Git hosts itself until there is a clear need, because that means holding credentials and making network calls on the person's behalf.
