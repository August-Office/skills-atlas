#!/bin/bash
# Prints the CHANGELOG.md section for a version, without its heading.
#   ./scripts/release-notes.sh 0.1.0
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:?usage: release-notes.sh <version>}"
notes="$(awk -v version="$version" '
    /^## \[/ { if (found) exit; found = index($0, "## [" version "]") == 1; next }
    found { print }
' CHANGELOG.md)"
if ! grep -q "[^[:space:]]" <<<"$notes"; then
    printf 'error: CHANGELOG.md has no "## [%s]" section\n' "$version" >&2
    exit 1
fi
printf '%s\n' "$notes" | sed -e '/./,$!d'
