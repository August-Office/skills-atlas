#!/bin/bash
# Packs ".build/Skills Atlas.app" into a compressed DMG and prints its path.
#
#   ./scripts/make-dmg.sh [path/to/Skills Atlas.app]
#
#   DMG_OUTPUT=path.dmg       Default: .build/SkillsAtlas-<version>.dmg
#   DMG_BACKGROUND=file.png   Optional Finder background image (shown when the volume opens).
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
if [[ -n "${DMG_BACKGROUND:-}" ]]; then
    [[ -f "$DMG_BACKGROUND" ]] || fail "DMG_BACKGROUND $DMG_BACKGROUND not found"
    mkdir "$stage/.background"
    cp "$DMG_BACKGROUND" "$stage/.background/background.png"
    # Lay out the window in a writable image, then convert it.
    hdiutil create -quiet -volname "$volume" -srcfolder "$stage" -fs HFS+ -format UDRW -ov "$work/rw.dmg"
    mounted="$(hdiutil attach "$work/rw.dmg" -nobrowse -noverify -noautoopen | awk -F'\t' '/\/Volumes\// { print $NF }')"
    osascript <<APPLESCRIPT || warn "couldn't lay out the Finder window; the DMG still works"
tell application "Finder"
    tell disk "$volume"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set bounds of container window to {200, 120, 760, 480}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 112
        set background picture of viewOptions to file ".background:background.png"
        set position of item "$app_name.app" of container window to {150, 170}
        set position of item "Applications" of container window to {410, 170}
        close
    end tell
end tell
APPLESCRIPT
    sync
    hdiutil detach "$mounted" -quiet
    mounted=""
    hdiutil convert -quiet "$work/rw.dmg" -format ULFO -o "$work/final.dmg"
else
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
