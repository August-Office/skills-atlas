#!/bin/bash
# Fills the Homebrew cask template with a release's version and DMG checksum.
#   ./scripts/render-cask.sh 0.1.0 path/to/SkillsAtlas-0.1.0.dmg > skills-atlas.rb
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:?usage: render-cask.sh <version> <dmg>}"
dmg="${2:?usage: render-cask.sh <version> <dmg>}"
sha="$(shasum -a 256 "$dmg" | awk '{ print $1 }')"
sed -e "s/^  version \".*\"$/  version \"$version\"/" \
    -e "s/^  sha256 \".*\"$/  sha256 \"$sha\"/" \
    packaging/homebrew/skills-atlas.rb
