#!/bin/bash
# Builds "Skills Atlas.app" in .build/ and prints its path.
#
#   CONFIGURATION=release|debug   Default release. Debug builds are native-only.
#   ARCHS="arm64 x86_64"          Architectures for a release build. Default: both (universal).
#   REQUIRE_UNIVERSAL=1           Fail instead of falling back to a native-only build.
#   REQUIRE_UPDATE_KEY=1          Fail when packaging/sparkle/public-ed-key.txt is empty.
#   REQUIRE_NOTARIZATION=1        Fail unless the app is Developer ID signed and notarised.
#   BUILD_NUMBER=N                Override CFBundleVersion (default: git commit count).
#   SPARKLE_PUBLIC_ED_KEY=...     Override the public update key from packaging/sparkle.
#   RELEASE_COMMIT=<sha>          Record this full commit SHA as AtlasReleaseCommit. Without it, the
#                                 key is recorded only when HEAD is the tag v$VERSION.
#
# Signing: ad-hoc by default. Set DEVELOPER_ID_APPLICATION (and notary credentials) for a
# Developer ID build with the hardened runtime and notarisation. See scripts/lib/common.sh.
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/common.sh

configuration="${CONFIGURATION:-release}"
version="$(app_version)"
build="$(build_number)"
native="$(uname -m)"
check_team
check_notarization_required
if [[ -n "${RELEASE_COMMIT:-}" && ! "$RELEASE_COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
    fail "RELEASE_COMMIT must be a full 40-character lowercase commit SHA"
fi

if [[ "$configuration" == release ]]; then
    read -r -a archs <<< "${ARCHS:-arm64 x86_64}"
else
    archs=("$native")
fi

mkdir -p .build
work="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

# Build each architecture separately: `swift build --arch a --arch b` needs Xcode's build system,
# while a single --arch works with Command Line Tools too.
# The app and the atlas command-line tool, which agents start as `atlas mcp`.
binaries=()
tools=()
bin=""
for arch in "${archs[@]}"; do
    note "Building $configuration for $arch"
    flags=(--configuration "$configuration" --arch "$arch")
    if [[ "$configuration" == release ]]; then flags+=(-Xswiftc -Osize); fi
    if swift build "${flags[@]}" --product SkillsAtlas && swift build "${flags[@]}" --product atlas; then
        path="$(swift build --configuration "$configuration" --arch "$arch" --show-bin-path)"
        # Xcode can reuse the same product path for both builds. Save each slice before the next build.
        binary="$work/SkillsAtlas-$arch"
        tool="$work/atlas-$arch"
        lipo "$path/SkillsAtlas" -verify_arch "$arch" || fail "the build output is missing $arch"
        lipo "$path/atlas" -verify_arch "$arch" || fail "the atlas build is missing $arch"
        cp "$path/SkillsAtlas" "$binary"
        cp "$path/atlas" "$tool"
        binaries+=("$binary")
        tools+=("$tool")
        if [[ "$arch" == "$native" || -z "$bin" ]]; then bin="$path"; fi
    elif [[ "$arch" != "$native" && "${REQUIRE_UNIVERSAL:-0}" != 1 ]]; then
        warn "couldn't cross-compile for $arch with this toolchain; this app will run on $native only."
        warn "Install Xcode, or set ARCHS=$native to silence this warning."
    else
        fail "build for $arch failed"
    fi
done
[[ ${#binaries[@]} -gt 0 ]] || fail "nothing was built"

staged="$work/$app_name.app"
contents="$staged/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources" "$contents/Frameworks" "$work/Atlas.iconset"
executable="$contents/MacOS/SkillsAtlas"
tool="$contents/MacOS/atlas"
if [[ ${#binaries[@]} -gt 1 ]]; then
    lipo -create "${binaries[@]}" -output "$executable"
    lipo -create "${tools[@]}" -output "$tool"
else
    mv "${binaries[0]}" "$executable"
    mv "${tools[0]}" "$tool"
fi

if [[ "${REQUIRE_UNIVERSAL:-0}" == 1 ]]; then
    for output in "$executable" "$tool"; do
        lipo "$output" -verify_arch arm64 x86_64 || fail "$(basename "$output") must contain both arm64 and x86_64"
    done
fi

# Sparkle ships one universal framework. ditto keeps its symlinks and signatures intact.
[[ -d "$bin/Sparkle.framework" ]] || fail "Sparkle.framework not found in $bin. Run 'swift package resolve'."
ditto "$bin/Sparkle.framework" "$contents/Frameworks/Sparkle.framework"
cp -R Sources/SkillsAtlas/Fonts Sources/SkillsAtlas/AgentLogos Sources/SkillsAtlas/Highlightr "$contents/Resources/"
cp LICENSE THIRD_PARTY_NOTICES.md CHANGELOG.md "$contents/Resources/"

# Load frameworks from the bundle, and drop absolute toolchain rpaths that point at this build machine.
rpaths="$(otool -l "$executable" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | sort -u)"
while IFS= read -r rpath; do
    case "$rpath" in
        /Library/Developer/*|/Applications/Xcode*) install_name_tool -delete_rpath "$rpath" "$executable" ;;
    esac
done <<< "$rpaths"
if ! grep -qx '@executable_path/../Frameworks' <<< "$rpaths"; then
    install_name_tool -add_rpath @executable_path/../Frameworks "$executable"
fi
# The tool links no frameworks from the bundle, but drop build-machine rpaths from it too.
tool_rpaths="$(otool -l "$tool" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | sort -u)"
while IFS= read -r rpath; do
    case "$rpath" in
        /Library/Developer/*|/Applications/Xcode*) install_name_tool -delete_rpath "$rpath" "$tool" ;;
    esac
done <<< "$tool_rpaths"
if [[ "$configuration" == release ]]; then strip -S -x "$executable" "$tool"; fi

year="$(date +%Y)"
cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>$app_name</string>
    <key>CFBundleName</key><string>$app_name</string>
    <key>CFBundleExecutable</key><string>SkillsAtlas</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>CFBundleIconFile</key><string>Atlas.icns</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key><string>$minimum_macos</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © $year Teodorik Mensl (augustoffice.com). MIT License.</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSDesktopFolderUsageDescription</key><string>Skills Atlas reads skill folders in projects you open from your Desktop.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>Skills Atlas reads skill folders in projects you open from your Documents folder.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>Skills Atlas reads skill folders you choose to review or install from your Downloads folder.</string>
    <key>SUFeedURL</key><string>$feed_url</string>
</dict>
</plist>
PLIST

# Sparkle verifies every update against this public key. SUEnableAutomaticChecks stays unset on
# purpose, so Sparkle asks the person before it checks automatically.
update_key="${SPARKLE_PUBLIC_ED_KEY:-$(tr -d '[:space:]' < packaging/sparkle/public-ed-key.txt 2>/dev/null || true)}"
if [[ -n "$update_key" ]]; then
    [[ "$update_key" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "the Sparkle public key isn't a base64 EdDSA key. See packaging/sparkle/README.md."
    /usr/libexec/PlistBuddy -c "Add :SUPublicEDKey string $update_key" "$contents/Info.plist"
    # Check the archive's EdDSA signature before Sparkle extracts it, and require a signed appcast.
    # generate_appcast signs the feed (and embedded release notes) when the app asks for this.
    /usr/libexec/PlistBuddy -c "Add :SUVerifyUpdateBeforeExtraction bool true" "$contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Add :SURequireSignedFeed bool true" "$contents/Info.plist"
elif [[ "${REQUIRE_UPDATE_KEY:-0}" == 1 ]]; then
    fail "packaging/sparkle/public-ed-key.txt is empty. See packaging/sparkle/README.md."
else
    warn "no Sparkle public key (packaging/sparkle/public-ed-key.txt), so updates are off in this build"
fi
# The release commit, so the Atlas Check workflow the app writes can pin the action to a commit
# instead of a tag someone could move. Only for a build of the exact release tag (or a commit
# given on purpose): a dev build doesn't know which release it is.
release_commit="${RELEASE_COMMIT:-}"
if [[ -n "$release_commit" ]]; then
    [[ "$release_commit" =~ ^[0-9a-f]{40}$ ]] || fail "RELEASE_COMMIT must be a full 40-character lowercase commit SHA"
elif git tag --points-at HEAD 2>/dev/null | grep -qx "v$version"; then
    release_commit="$(git rev-parse HEAD)"
fi
if [[ -n "$release_commit" ]]; then
    /usr/libexec/PlistBuddy -c "Add :AtlasReleaseCommit string $release_commit" "$contents/Info.plist"
    note "Recording release commit $release_commit"
fi
plutil -lint -s "$contents/Info.plist"

for size in 16 32 128 256 512; do
    for scale in 1 2; do
        pixels=$((size * scale))
        suffix=""
        if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
        sips -s format png -z "$pixels" "$pixels" assets/icon.svg \
            --out "$work/Atlas.iconset/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$work/Atlas.iconset" -o "$contents/Resources/Atlas.icns"

# Sign inside out. Sparkle's helpers need their own signatures; --deep would strip the
# Downloader service's entitlements. https://sparkle-project.org/documentation/sandboxing/#code-signing
if developer_id_signing; then note "Signing with Developer ID"; else note "Signing ad hoc for local use"; fi
sign=()
while IFS= read -r arg; do sign+=("$arg"); done < <(codesign_args)
sparkle="$contents/Frameworks/Sparkle.framework"
codesign "${sign[@]}" "$sparkle/Versions/B/XPCServices/Installer.xpc"
codesign "${sign[@]}" --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
codesign "${sign[@]}" "$sparkle/Versions/B/Autoupdate"
codesign "${sign[@]}" "$sparkle/Versions/B/Updater.app"
codesign "${sign[@]}" "$sparkle"
codesign "${sign[@]}" --identifier "$bundle_id.atlas" "$tool"
if developer_id_signing; then
    codesign "${sign[@]}" --entitlements packaging/SkillsAtlas.entitlements "$staged"
else
    codesign "${sign[@]}" "$staged"
fi
codesign --verify --strict --deep "$staged"

if notary_available; then
    ditto -c -k --keepParent "$staged" "$work/notarize.zip"
    notarize "$work/notarize.zip"
    xcrun stapler staple "$staged"
elif developer_id_signing; then
    warn "no notary credentials, so this Developer ID build isn't notarised"
fi

# Validate the staged bundle before replacing a working local build.
"$tool" --version >/dev/null || fail "the bundled atlas tool doesn't run"
app="$PWD/.build/$app_name.app"
if [[ -e "$app" ]]; then mv "$app" "$work/previous.app"; fi
if ! mv "$staged" "$app"; then
    if [[ -e "$work/previous.app" ]]; then mv "$work/previous.app" "$app"; fi
    exit 1
fi
note "Built $app_name $version ($build) for $(lipo -archs "$app/Contents/MacOS/SkillsAtlas")"
printf '%s\n' "$app"
