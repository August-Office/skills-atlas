# Security policy

## Reporting a vulnerability

Please don't open a public issue for a security problem. Report it privately through GitHub:
**[Report a vulnerability](https://github.com/August-Office/skills-atlas/security/advisories/new)**
(the **Security** tab → **Report a vulnerability**).

Include what you found, the steps or a sample skill that reproduces it, the Skills Atlas version
(**Skills Atlas → About Skills Atlas**) and your macOS version. We aim to acknowledge a report within
five working days and will keep you updated until it's fixed. We're happy to credit you in the
release notes.

## Supported versions

Security fixes go into the latest release, which installed copies receive through
**Check for Updates…**. Older versions aren't patched.

## Scope

In scope: the Skills Atlas app, the `atlas` command-line tool, and the release pipeline in this
repository (build scripts, workflows, Sparkle feed and Homebrew cask). Examples: a skill that makes
Atlas run code, write outside the folder you chose, or install something other than what you
reviewed; a bypass of the install review or fingerprint check; a way to serve a forged update.

Out of scope: malicious content in third-party skills that Atlas correctly shows and flags, and
problems in the agents themselves. Atlas's checks are static and can't prove a skill safe; see the
[security model](docs/SECURITY.md) for what Atlas does and doesn't promise.
