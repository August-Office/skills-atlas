#!/bin/bash
# Regenerates packaging/dmg/background.tiff, the DMG window background that make-dmg.sh uses.
#
#   ./scripts/make-dmg-background.sh [light|dark]     Default: light
#
# Compiles scripts/dmg-background.swift together with Sources/SkillsAtlas/AtlasArt.swift (so the
# horizon is the app's own), renders a 1x and a 2x PNG, and joins them into one Retina TIFF.
# Commit the result. Rerun it after changing the horizon in AtlasArt.swift or the window size.
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/common.sh

tone="${1:-light}"
[[ "$tone" == light || "$tone" == dark ]] || fail "usage: $0 [light|dark]"

work="$(mktemp -d "${TMPDIR:-/tmp}/atlas-dmg-bg.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

note "Building the background renderer"
swiftc -parse-as-library -O scripts/dmg-background.swift Sources/SkillsAtlas/AtlasArt.swift -o "$work/dmg-background"
"$work/dmg-background" "$work" "$tone"

mkdir -p packaging/dmg
tiffutil -cathidpicheck "$work/bg.png" "$work/bg@2x.png" -out packaging/dmg/background.tiff
note "Wrote packaging/dmg/background.tiff ($tone)"
