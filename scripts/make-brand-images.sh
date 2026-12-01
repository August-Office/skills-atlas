#!/bin/bash
# Regenerates assets/social-preview.png and assets/avatar.png from the app's orb.
#
#   ./scripts/make-brand-images.sh
#
# Compiles scripts/brand-images.swift together with Sources/SkillsAtlas/AtlasArt.swift, so the
# images use the app's own orb, and the Geist fonts the app bundles. Commit the results. The social
# preview goes in the repository's Settings > Social preview; GitHub has no API for it.
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/common.sh

work="$(mktemp -d "${TMPDIR:-/tmp}/atlas-brand.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

note "Building the brand image renderer"
swiftc -parse-as-library -O scripts/brand-images.swift Sources/SkillsAtlas/AtlasArt.swift -o "$work/brand-images"
mkdir -p assets
"$work/brand-images" Sources/SkillsAtlas/Fonts assets
note "Wrote assets/social-preview.png and assets/avatar.png"
