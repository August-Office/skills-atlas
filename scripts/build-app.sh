#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
configuration="${CONFIGURATION:-release}"
if [[ "$configuration" == release ]]; then
    swift build --configuration release --product SkillsAtlas -Xswiftc -Osize
else
    swift build --configuration "$configuration" --product SkillsAtlas
fi
bin="$(swift build --configuration "$configuration" --show-bin-path)"
app="$PWD/.build/Skills Atlas.app"
work="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
staged="$work/Skills Atlas.app"
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources" "$work/Atlas.iconset"
cp "$bin/SkillsAtlas" "$staged/Contents/MacOS/SkillsAtlas"
cp -R Sources/SkillsAtlas/Fonts Sources/SkillsAtlas/AgentLogos "$staged/Contents/Resources/"
if [[ "$configuration" == release ]]; then
    strip -S -x "$staged/Contents/MacOS/SkillsAtlas"
fi

cat > "$staged/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDisplayName</key><string>Skills Atlas</string>
    <key>CFBundleName</key><string>Skills Atlas</string>
    <key>CFBundleExecutable</key><string>SkillsAtlas</string>
    <key>CFBundleIdentifier</key><string>com.skillsatlas.local</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleIconFile</key><string>Atlas.icns</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

for size in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((size * scale))
        suffix=""
        if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
        sips -s format png -z "$pixels" "$pixels" assets/icon.svg \
            --out "$work/Atlas.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done

iconutil -c icns "$work/Atlas.iconset" -o "$staged/Contents/Resources/Atlas.icns"
codesign --force --sign - "$staged"
if [[ -e "$app" ]]; then mv "$app" "$work/previous.app"; fi
if ! mv "$staged" "$app"; then
    if [[ -e "$work/previous.app" ]]; then mv "$work/previous.app" "$app"; fi
    exit 1
fi
printf '%s\n' "$app"
