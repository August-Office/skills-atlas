#!/bin/bash
# Packs ".build/Skills Atlas.app" into a compressed DMG and prints its path.
#
#   ./scripts/make-dmg.sh [path/to/Skills Atlas.app]
#
#   DMG_OUTPUT=path.dmg       Default: .build/SkillsAtlas-<version>.dmg
#   REQUIRE_DMG_LAYOUT=1     Fail when Finder can't lay out the window (the release workflow sets it).
#   DMG_BACKGROUND=file       Finder background (.tiff or .png). Default: packaging/dmg/background.tiff,
#                             the app's horizon. Regenerate it with ./scripts/make-dmg-background.sh.
#
# The window is 900 x 440 points of content (Finder won't make it much narrower) with the app at
# x 300 and Applications at x 600, both centred on y 170. The bounds add 28 points for the title bar.
# The background draws its arrow between them from the same numbers
# (scripts/dmg-background.swift), so change them together.
#
# Signs the DMG with DEVELOPER_ID_APPLICATION and notarises and staples it when notary credentials
# exist (see scripts/lib/common.sh). Without them the DMG is unsigned, which is fine for local tests.
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/common.sh

app="${1:-$PWD/.build/$app_name.app}"
[[ -d "$app" ]] || fail "$app not found. Run ./scripts/build-app.sh first."
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
output="${DMG_OUTPUT:-$PWD/.build/SkillsAtlas-$version.dmg}"
volume="$app_name $version"
check_team
check_notarization_required

codesign --verify --strict --deep "$app" || fail "$app isn't validly signed"

work="$(mktemp -d "${TMPDIR:-/tmp}/atlas-dmg.XXXXXXXX")"
mounted=""
cleanup() {
    if [[ -n "$mounted" ]]; then hdiutil detach "$mounted" -quiet || hdiutil detach "$mounted" -force -quiet || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

stage="$work/stage"
mkdir -p "$stage"
ditto "$app" "$stage/$app_name.app"
ln -s /Applications "$stage/Applications"

note "Creating $volume"
background="${DMG_BACKGROUND:-packaging/dmg/background.tiff}"
if [[ -f "$background" ]]; then
    ext="${background##*.}"
    [[ "$ext" == tiff || "$ext" == png ]] || fail "DMG_BACKGROUND must be a .tiff or .png file"
    mkdir "$stage/.background"
    cp "$background" "$stage/.background/background.$ext"
    # Lay out the window in a writable image, then convert it.
    hdiutil create -quiet -volname "$volume" -srcfolder "$stage" -fs HFS+ -format UDRW -ov "$work/rw.dmg"
    mounted="$(hdiutil attach "$work/rw.dmg" -nobrowse -noverify -noautoopen | awk -F'\t' '/\/Volumes\// { print $NF }')"
    if ! width="$(osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$volume"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        try
            set pathbar visible of container window to false
        end try
        set bounds of container window to {200, 120, 1100, 588}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set background picture of viewOptions to file ".background:background.$ext"
        set position of item "$app_name.app" of container window to {300, 170}
        set position of item "Applications" of container window to {600, 170}
        set actual to bounds of container window
        close
    end tell
end tell
return ((item 3 of actual) - (item 1 of actual)) as text
APPLESCRIPT
)"; then
        [[ "${REQUIRE_DMG_LAYOUT:-0}" != 1 ]] || fail "couldn't lay out the Finder window"
        warn "couldn't lay out the Finder window; the DMG still works but opens without its background"
    elif ! [[ "$width" =~ ^[0-9]+$ ]] || (( width < 880 || width > 920 )); then
        # The background is drawn for 900 points. Finder may land a few points off, which nobody sees;
        # more than 20 puts the horizon visibly off-centre.
        [[ "${REQUIRE_DMG_LAYOUT:-0}" != 1 ]] || fail "Finder made the window $width points wide instead of 900"
        warn "Finder made the window $width points wide instead of 900, so the horizon is off-centre"
    else
        note "Finder window: $width points wide"
    fi
    sync
    hdiutil detach "$mounted" -quiet
    mounted=""
    hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$work/final.dmg"
else
    [[ -z "${DMG_BACKGROUND:-}" ]] || fail "DMG_BACKGROUND $DMG_BACKGROUND not found"
    warn "$background not found, so the DMG window has no background"
    hdiutil create -quiet -volname "$volume" -srcfolder "$stage" -fs HFS+ -format ULFO -ov "$work/final.dmg"
fi

if developer_id_signing; then
    note "Signing the disk image"
    codesign --force --sign "$DEVELOPER_ID_APPLICATION" --timestamp "$work/final.dmg"
    if notary_available; then
        notarize "$work/final.dmg"
        xcrun stapler staple "$work/final.dmg"
    else
        warn "no notary credentials, so the DMG isn't notarised"
    fi
fi
hdiutil verify -quiet "$work/final.dmg"

mkdir -p "$(dirname "$output")"
mv -f "$work/final.dmg" "$output"
note "SHA-256 $(shasum -a 256 "$output" | awk '{ print $1 }')"
printf '%s\n' "$output"
