# Shared helpers for build-app.sh and make-dmg.sh. Source it; don't run it.
#
# Signing and notarisation are opt-in through environment variables. Nothing here prints their values.
#   DEVELOPER_ID_APPLICATION   Signing identity, e.g. "Developer ID Application: Name (TEAMID)".
#                              Unset means ad-hoc signing for local use.
#   APPLE_TEAM_ID              Optional. Checked against the identity when set.
#   Notarisation, one of:
#     NOTARY_KEYCHAIN_PROFILE  A profile saved with `xcrun notarytool store-credentials`.
#     APP_STORE_CONNECT_API_KEY_PATH + APP_STORE_CONNECT_KEY_ID + APP_STORE_CONNECT_ISSUER_ID
#   NOTARIZE=0                 Skip notarisation even when credentials exist.
#   REQUIRE_NOTARIZATION=1     Fail unless the build is Developer ID signed and notarised. The
#                              release workflow sets it so a release can't ship un-notarised.

bundle_id="com.augustoffice.SkillsAtlas"
app_name="Skills Atlas"
minimum_macos="14.0"
feed_url="https://github.com/August-Office/skills-atlas/releases/latest/download/appcast.xml"

note() { printf '==> %s\n' "$*" >&2; }
warn() { printf 'warning: %s\n' "$*" >&2; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

app_version() {
    local version
    version="$(tr -d '[:space:]' < VERSION)"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+([-.][0-9A-Za-z.]+)?$ ]] || fail "VERSION must be a semantic version, found '$version'"
    printf '%s' "$version"
}

# Monotonic build number for CFBundleVersion: the commit count, unless BUILD_NUMBER overrides it.
build_number() {
    if [[ -n "${BUILD_NUMBER:-}" ]]; then
        printf '%s' "$BUILD_NUMBER"
    elif count="$(git rev-list --count HEAD 2>/dev/null)"; then
        printf '%s' "$count"
    else
        warn "not a git checkout (or a shallow clone); using build number 1"
        printf '1'
    fi
}

developer_id_signing() { [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; }

signing_identity() {
    if developer_id_signing; then printf '%s' "$DEVELOPER_ID_APPLICATION"; else printf -- '-'; fi
}

# codesign arguments for the current mode. Developer ID adds the hardened runtime and a secure timestamp.
codesign_args() {
    if developer_id_signing; then
        printf '%s\n' --force --sign "$DEVELOPER_ID_APPLICATION" --options runtime --timestamp
    else
        printf '%s\n' --force --sign -
    fi
}

check_team() {
    developer_id_signing || return 0
    [[ -z "${APPLE_TEAM_ID:-}" ]] && return 0
    [[ "$DEVELOPER_ID_APPLICATION" == *"($APPLE_TEAM_ID)"* ]] || fail "DEVELOPER_ID_APPLICATION doesn't belong to APPLE_TEAM_ID"
}

notary_available() {
    [[ "${NOTARIZE:-1}" != 0 ]] || return 1
    developer_id_signing || return 1
    [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]] && return 0
    [[ -n "${APP_STORE_CONNECT_API_KEY_PATH:-}" && -n "${APP_STORE_CONNECT_KEY_ID:-}" && -n "${APP_STORE_CONNECT_ISSUER_ID:-}" ]]
}

# Fails when REQUIRE_NOTARIZATION=1 but signing or notary credentials are missing.
check_notarization_required() {
    [[ "${REQUIRE_NOTARIZATION:-0}" == 1 ]] || return 0
    developer_id_signing || fail "REQUIRE_NOTARIZATION=1 but DEVELOPER_ID_APPLICATION is not set"
    [[ "${NOTARIZE:-1}" != 0 ]] || fail "REQUIRE_NOTARIZATION=1 contradicts NOTARIZE=0"
    notary_available || fail "REQUIRE_NOTARIZATION=1 but no notary credentials (NOTARY_KEYCHAIN_PROFILE or the APP_STORE_CONNECT_* variables)"
}

# Submits a .zip or .dmg and waits for the verdict. Prints Apple's log on failure.
notarize() {
    local file="$1" credentials=() result status id
    if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
        credentials=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
    else
        credentials=(--key "$APP_STORE_CONNECT_API_KEY_PATH" --key-id "$APP_STORE_CONNECT_KEY_ID" --issuer "$APP_STORE_CONNECT_ISSUER_ID")
    fi
    note "Notarising $(basename "$file") (this can take several minutes)"
    result="$(mktemp)"
    if ! xcrun notarytool submit "$file" "${credentials[@]}" --wait --output-format plist > "$result"; then
        rm -f "$result"
        fail "notarytool submit failed"
    fi
    status="$(/usr/libexec/PlistBuddy -c 'Print :status' "$result" 2>/dev/null || true)"
    id="$(/usr/libexec/PlistBuddy -c 'Print :id' "$result" 2>/dev/null || true)"
    rm -f "$result"
    if [[ "$status" != Accepted ]]; then
        if [[ -n "$id" ]]; then xcrun notarytool log "$id" "${credentials[@]}" >&2 || true; fi
        fail "notarisation finished with status '${status:-unknown}'"
    fi
    note "Notarisation accepted ($id)"
}
