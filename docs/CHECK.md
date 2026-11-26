# Atlas Check

Atlas Check runs the app's security and format checks on the skills in a repository: risky script
patterns, prompt injection, hidden files, broad `allowed-tools`, and `SKILL.md` problems against the
[Agent Skills specification](https://agentskills.io/specification). Use it in CI so a skill can't change
without someone seeing what the checks found.

The checks look for known patterns. A clean result doesn't prove a skill is safe. See
[SECURITY.md](SECURITY.md) for the rules.

## In GitHub Actions

In Skills Atlas, right-click a project in the sidebar and choose **Add Atlas Check Workflow…**. Atlas
shows the workflow, then writes `.github/workflows/skills-atlas-check.yml`. It never replaces an existing
file. Commit it to turn it on.

Or add the step yourself. It needs a macOS runner:

```yaml
jobs:
  check:
    runs-on: macos-15
    steps:
      - uses: actions/checkout@v7
        with:
          persist-credentials: false
      - uses: August-Office/skills-atlas@<full commit SHA of the release> # v0.1.0
        with:
          fail-on: critical
```

| Input | Default | Meaning |
|---|---|---|
| `path` | `.` | Folders to check, one per line. Every `SKILL.md` below them is reviewed. |
| `fail-on` | `critical` | Fail when a finding is at this severity or worse: `info`, `warning` or `critical`. |
| `sarif-file` | | Also write a SARIF report to this path. Output: `sarif-file`. |
| `upload-sarif` | `false` | Upload the report to GitHub code scanning. Needs `permissions: security-events: write`. |

Each finding appears as an annotation on the pull request's diff, at its file and line, and the job
summary lists every package. The action builds `atlas` from source on the first run and caches it.

Pin the release's full commit SHA, with the version as a comment, never a branch: a security check
should change only when you choose, and a tag can be moved. A release build of the app knows its commit
and writes it into the workflow. Other builds use the `@vX.Y.Z` tag and add a comment asking you to pin it.

## On the command line

```sh
atlas check [<path> ...] [--format text|json|github|sarif] [--fail-on info|warning|critical] [--no-fail] [--sarif <file>]
```

`atlas check` finds every folder with a `SKILL.md` under the paths (the current folder by default), or
takes a `SKILL.md` path as its folder; any other file is an error. It skips `.git`, `node_modules` and
build output, and doesn't look inside a package once it has found one. Agents follow links, so the check
does too: a link to a folder with a `SKILL.md` is checked wherever it points, a link to any other folder
is followed only when it stays inside the checked paths, and every other link is listed as "not checked".
Each folder is visited once, so link loops end. Paths in the report are relative to the current folder.

- `text`: one line per finding, grouped by package, then totals.
- `json`: packages, findings, review notes and counts.
- `github`: [workflow commands](https://docs.github.com/actions/reference/workflow-commands-for-github-actions) that annotate the pull request.
- `sarif`: [SARIF 2.1.0](https://docs.oasis-open.org/sarif/sarif/v2.1.0/), for code scanning and other tools.

It exits 1 when a finding is at `--fail-on` (default `critical`) or worse, 0 otherwise, or with
`--no-fail`. A path that doesn't exist, or a folder with no `SKILL.md`, is an error (exit 3) even when
other paths were checked. `--sarif` writes a report file in
addition to the chosen output, replacing an earlier one.
