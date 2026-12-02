#!/bin/bash
# Renders the app's screens against a fixture library and compares them with the baselines in
# Tests/Snapshots. Exits non-zero when a screen changed more than the tolerance allows.
#
#   scripts/snapshots.sh                 Build, render, compare.
#   scripts/snapshots.sh --record        Render and replace the baselines (only the named modes' when given).
#   scripts/snapshots.sh --skip-build    Reuse the debug build already in .build.
#   scripts/snapshots.sh home health     Only these modes.
#
#   SNAPSHOT_OUT=dir                     Where renders and diffs go. Default .build/snapshots.
#
# The fixture is Tests/Fixtures/SnapshotLibrary: a fake home with a few skills, no network and a
# frozen clock (see Sources/AtlasCore/FixtureMode.swift). Real skills never reach a baseline.
#
# Not covered: breath and orb, which animate on purpose; routes, promo, command and portability,
# which need the network or a project folder; tour, which repeats screens other modes show; and
# the ATLAS_SNAPSHOT_NETWORK steps of the default run.
set -euo pipefail
cd "$(dirname "$0")/.."

record=0
build=1
requested=()
for argument in "$@"; do
    case "$argument" in
        --record) record=1 ;;
        --skip-build) build=0 ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        -*) echo "Unknown option $argument" >&2; exit 64 ;;
        *) requested+=("$argument") ;;
    esac
done

# Modes that draw both appearances themselves, and modes that draw one and run twice.
both=(home quickfind highlight health activity icloud installers welcome use whatsnew)
single=(narrow sidebar settings)
if [[ ${#requested[@]} -gt 0 ]]; then
    modes=("${requested[@]}")
else
    modes=("${both[@]}" "${single[@]}")
fi

out="${SNAPSHOT_OUT:-$PWD/.build/snapshots}"
raw="$out/rendered"
baselines="$PWD/Tests/Snapshots"
rm -rf "$out"
mkdir -p "$raw"

if [[ $build == 1 ]]; then
    swift build --product SkillsAtlas
    # swiftc needs the SDK's Foundation and AppKit, which the Swift toolchain finds on its own.
fi
app="$(swift build --product SkillsAtlas --show-bin-path)/SkillsAtlas"
[[ -x "$app" ]] || { echo "No debug build at $app" >&2; exit 1; }

# An unbundled Swift executable uses its filename as its preferences domain. Keep the fixture
# executable beside the build products so SwiftPM still finds its resources and frameworks.
fixture_app=$(mktemp "$(dirname "$app")/SkillsAtlasSnapshot-XXXXXXXX")
fixture_domain=$(basename "$fixture_app")
cleanup_fixture_app() {
    defaults delete "$fixture_domain" >/dev/null 2>&1 || true
    rm -f "$fixture_app"
}
trap cleanup_fixture_app EXIT
cp -p "$app" "$fixture_app"

mkdir -p .build
differ=".build/snapshot-diff"
if [[ ! -x "$differ" || scripts/snapshot-diff.swift -nt "$differ" ]]; then
    swiftc -O scripts/snapshot-diff.swift -o "$differ"
fi

# A copy of the fixture with one modification time, so dates in the UI don't follow the checkout.
# Setting an older modification time also pulls the creation time back on APFS. The copy lives at
# a fixed path because the inspector shows folder paths, and a checkout path would differ per machine.
# Each run gets a fresh copy, since some modes (icloud) change skill folders.
fixture="/private/tmp/skills-atlas-fixture"
fresh_fixture() {
    rm -rf "$fixture"
    mkdir -p "$fixture"
    cp -R Tests/Fixtures/SnapshotLibrary/. "$fixture/"
    find "$fixture" -exec touch -t 202606010900 {} +
}

in_set() {
    local wanted="$1"
    shift
    for item in "$@"; do [[ "$item" == "$wanted" ]] && return 0; done
    return 1
}

# Runs the app once and gives up after two minutes, since a stuck window would hang CI.
render() {
    local mode="$1" appearance="$2" folder="$3"
    mkdir -p "$folder"
    fresh_fixture
    # Give each launch fresh preferences, including when the developer has used the debug app.
    defaults delete "$fixture_domain" >/dev/null 2>&1 || true
    local prefs="$fixture/preferences"
    mkdir -p "$prefs/Library/Preferences"
    env CFFIXED_USER_HOME="$prefs" ATLAS_SNAPSHOTS="$folder" ATLAS_SNAPSHOT_ONLY="$mode" ATLAS_SNAPSHOT_FIXTURE="$fixture" \
        ${appearance:+ATLAS_SNAPSHOT_APPEARANCE="$appearance"} \
        TZ=UTC LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 AppleLanguages='(en)' AppleLocale=en_US \
        perl -e 'alarm shift; exec @ARGV' 120 "$fixture_app" >"$out/$mode-${appearance:-both}.log" 2>&1 \
        || { echo "Rendering $mode ($appearance) failed. See $out/$mode-${appearance:-both}.log" >&2; return 1; }
}

for mode in "${modes[@]}"; do
    if in_set "$mode" "${single[@]}"; then
        for appearance in light dark; do
            echo "Rendering $mode, $appearance"
            render "$mode" "$appearance" "$out/part-$appearance"
            for file in "$out/part-$appearance"/*.png; do
                [[ -e "$file" ]] || continue
                mv "$file" "$raw/$(basename "$file" .png)-$appearance.png"
            done
        done
    else
        echo "Rendering $mode"
        render "$mode" "" "$out/part"
        mv "$out/part"/*.png "$raw/" 2>/dev/null || true
    fi
done
rm -rf "$out"/part "$out"/part-*

# A capture that didn't match its window on screen (Mission Control or another app's overlay
# was in the way, since a run shares the desktop) falls back to drawing the view, which differs
# a little from a screen capture. Say so, so a failure below isn't mistaken for a UI change.
if grep -h "^snapshot:" "$out"/*.log 2>/dev/null; then
    echo "Some windows were covered or shrunk on screen during the run. Leave the Mac alone and run again." >&2
fi

# Quick Find's empty list selects the row under the pointer.
for ignored in quickfind-light-empty-w1 quickfind-dark-empty-w1; do
    rm -f "$raw/$ignored.png"
done

if [[ $record == 1 ]]; then
    # Recording some modes replaces only their baselines. A full run starts the folder afresh, so
    # baselines for screens that no longer render go away.
    [[ ${#requested[@]} -eq 0 ]] && rm -f "$baselines"/*.png
    "$differ" record "$raw" "$baselines"
    exit 0
fi

# A run of a subset only compares what it rendered.
compare_from="$baselines"
if [[ ${#requested[@]} -gt 0 ]]; then
    compare_from="$out/baseline-subset"
    mkdir -p "$compare_from"
    for file in "$raw"/*.png; do
        [[ -e "$baselines/$(basename "$file")" ]] && cp "$baselines/$(basename "$file")" "$compare_from/"
    done
fi
"$differ" compare "$raw" "$compare_from" "$out/diffs"
