#!/usr/bin/env bash
# Wraps the packaged OpenToolbox.app in a drag-to-Applications disk image,
# optionally signing, notarizing, and stapling the disk image.
#
# Usage: scripts/make-dmg.sh [--release | --skip-notarize] [version]
# Environment (optional for local ad-hoc builds; required for --release):
#   OPENTOOLBOX_SIGN_IDENTITY   Developer ID Application identity name or SHA-1 hash
#   OPENTOOLBOX_NOTARY_PROFILE  xcrun notarytool Keychain profile name
# Input:  .build/release-app/dist/OpenToolbox.app (from scripts/package-app.sh)
# Output: .build/release-app/dist/OpenToolbox-<version>-macOS-universal.dmg (+ .sha256)
set -euo pipefail

usage() {
    echo "usage: scripts/make-dmg.sh [--release | --skip-notarize] [version]" >&2
    exit 1
}

RELEASE_MODE=0
SKIP_NOTARIZE=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --release)
            RELEASE_MODE=1
            shift
            ;;
        --skip-notarize)
            SKIP_NOTARIZE=1
            shift
            ;;
        --)
            shift
            break
            ;;
        -*)
            echo "error: unknown option $1" >&2
            usage
            ;;
        *)
            break
            ;;
    esac
done

[ "$#" -le 1 ] || usage
if [ "$#" -eq 1 ]; then
    case "$1" in
        -*)
            echo "error: option $1 must appear before [version]" >&2
            usage
            ;;
    esac
fi

if [ "$RELEASE_MODE" -eq 1 ] && [ "$SKIP_NOTARIZE" -eq 1 ]; then
    echo "error: --release and --skip-notarize cannot be combined" >&2
    exit 1
fi

SIGN_IDENTITY="${OPENTOOLBOX_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${OPENTOOLBOX_NOTARY_PROFILE:-}"
if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "error: leave OPENTOOLBOX_SIGN_IDENTITY unset for an unsigned disk image instead of setting '-'" >&2
    exit 1
fi
if [ "$RELEASE_MODE" -eq 1 ]; then
    if [ -z "$SIGN_IDENTITY" ] || [ -z "$NOTARY_PROFILE" ]; then
        echo "error: --release requires both OPENTOOLBOX_SIGN_IDENTITY and OPENTOOLBOX_NOTARY_PROFILE" >&2
        exit 1
    fi
fi
if [ -n "$NOTARY_PROFILE" ] && [ -z "$SIGN_IDENTITY" ]; then
    echo "error: OPENTOOLBOX_NOTARY_PROFILE requires OPENTOOLBOX_SIGN_IDENTITY" >&2
    exit 1
fi
if [ "$SKIP_NOTARIZE" -eq 1 ] && [ -z "$SIGN_IDENTITY" ]; then
    echo "error: --skip-notarize requires OPENTOOLBOX_SIGN_IDENTITY" >&2
    exit 1
fi
if [ -n "$SIGN_IDENTITY" ] && [ -z "$NOTARY_PROFILE" ] && [ "$SKIP_NOTARIZE" -eq 0 ]; then
    echo "error: OPENTOOLBOX_SIGN_IDENTITY is set without OPENTOOLBOX_NOTARY_PROFILE; set OPENTOOLBOX_NOTARY_PROFILE or pass --skip-notarize" >&2
    exit 1
fi

SHOULD_NOTARIZE=0
if [ -n "$NOTARY_PROFILE" ] && [ "$SKIP_NOTARIZE" -eq 0 ]; then
    SHOULD_NOTARIZE=1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/release-app"
DIST="$WORK/dist"
APP="$DIST/OpenToolbox.app"
STAGE="$WORK/dmg-stage"

if [ ! -d "$APP" ]; then
    echo "error: $APP not found; run scripts/package-app.sh first" >&2
    exit 1
fi
APP_VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
VERSION="${1:-$APP_VERSION}"
if [ "$VERSION" != "$APP_VERSION" ]; then
    echo "error: version $VERSION does not match the app's version $APP_VERSION" >&2
    exit 1
fi

if [ -n "$SIGN_IDENTITY" ]; then
    identities="$(security find-identity -v -p codesigning)"
    matched_identities="$(printf '%s\n' "$identities" | SIGN_ID="$SIGN_IDENTITY" awk '
        BEGIN { id = ENVIRON["SIGN_ID"] }
        match($0, /"[^"]+"/) {
            name = substr($0, RSTART + 1, RLENGTH - 2)
            hash = $2
            if (name == id || toupper(hash) == toupper(id)) {
                print $0
            }
        }
    ')"
    if [ -z "$matched_identities" ]; then
        echo "error: signing identity not found among valid codesigning certificates" >&2
        exit 1
    fi
    match_count="$(printf '%s\n' "$matched_identities" | wc -l | tr -d ' ')"
    if [ "$match_count" -gt 1 ]; then
        echo "error: signing identity matches multiple certificates; pass the certificate SHA-1 hash in OPENTOOLBOX_SIGN_IDENTITY" >&2
        exit 1
    fi
    if { [ "$RELEASE_MODE" -eq 1 ] || [ "$SHOULD_NOTARIZE" -eq 1 ]; } && ! grep -q '"Developer ID Application:' <<<"$matched_identities"; then
        echo "error: notarized and --release builds require a Developer ID Application certificate" >&2
        exit 1
    fi
    codesign --verify --deep --strict --verbose=2 "$APP"
    app_sign_info="$(codesign -dvv "$APP" 2>&1)"
    if ! grep -Eq '^CodeDirectory .*flags=.*\bruntime\b' <<<"$app_sign_info"; then
        echo "error: $APP is missing Hardened Runtime; re-run scripts/package-app.sh with OPENTOOLBOX_SIGN_IDENTITY" >&2
        exit 1
    fi
    if ! grep -q '^Timestamp=' <<<"$app_sign_info"; then
        echo "error: $APP is missing a secure timestamp; re-run scripts/package-app.sh with OPENTOOLBOX_SIGN_IDENTITY" >&2
        exit 1
    fi
    app_team_id="$(grep -E '^TeamIdentifier=[A-Z0-9]{10}$' <<<"$app_sign_info" | head -n 1 | cut -d= -f2 || true)"
    if [ -z "$app_team_id" ]; then
        echo "error: $APP is missing a valid TeamIdentifier; re-run scripts/package-app.sh with OPENTOOLBOX_SIGN_IDENTITY" >&2
        exit 1
    fi
    if { [ "$RELEASE_MODE" -eq 1 ] || [ "$SHOULD_NOTARIZE" -eq 1 ]; } && ! grep -q '^Authority=Developer ID Application:' <<<"$app_sign_info"; then
        echo "error: $APP is not signed with a Developer ID Application certificate" >&2
        exit 1
    fi
    if [ "$SHOULD_NOTARIZE" -eq 1 ]; then
        xcrun stapler validate "$APP"
    fi
fi

submit_notarization() {
    local artifact="$1"
    local result_json="$WORK/notary-dmg-result.json"
    local submit_ok=1
    rm -f "$result_json"
    if ! xcrun notarytool submit "$artifact" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait \
        --output-format json > "$result_json"; then
        submit_ok=0
    fi
    local status
    status="$(plutil -extract status raw "$result_json" 2>/dev/null || true)"
    if [ "$submit_ok" -ne 1 ] || [ "$status" != "Accepted" ]; then
        echo "error: notarization failed for $artifact (status: ${status:-unknown})" >&2
        [ -s "$result_json" ] && cat "$result_json" >&2
        local submission_id
        submission_id="$(plutil -extract id raw "$result_json" 2>/dev/null || true)"
        if [ -n "$submission_id" ]; then
            echo "==> Notarization log ($submission_id)" >&2
            xcrun notarytool log "$submission_id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
        fi
        rm -f "$result_json"
        exit 1
    fi
    rm -f "$result_json"
}

DMG_NAME="OpenToolbox-$VERSION-macOS-universal.dmg"
DMG_PATH="$DIST/$DMG_NAME"

rm -rf "$STAGE" "$DMG_PATH" "$DMG_PATH.sha256"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/OpenToolbox.app"
ln -s /Applications "$STAGE/Applications"

echo "==> Creating $DMG_NAME"
hdiutil create -volname "OpenToolbox $VERSION" -srcfolder "$STAGE" -format UDZO -ov "$DMG_PATH"
rm -rf "$STAGE"
hdiutil verify "$DMG_PATH"

echo "==> Checking the app inside the disk image"
DMG_REAL_PATH="$(cd "$DIST" && pwd -P)/$DMG_NAME"
attached_device() {
    local info count path i
    info="$(hdiutil info -plist)" || return 1
    count="$(plutil -extract images raw - <<<"$info")" || return 1
    for ((i = 0; i < count; i++)); do
        path="$(plutil -extract "images.$i.image-path" raw - <<<"$info")" || return 1
        if [ "$path" = "$DMG_REAL_PATH" ]; then
            plutil -extract "images.$i.system-entities.0.dev-entry" raw - <<<"$info"
            return
        fi
    done
}
detach_dmg() {
    local device
    device="$(attached_device)" || return 1
    [ -n "$device" ] || return 0
    diskutil eject "$device" >/dev/null 2>&1 || hdiutil detach "$device" -quiet
}
trap 'detach_dmg || true' EXIT

attach_info="$(hdiutil attach -readonly -nobrowse -plist "$DMG_REAL_PATH")"
entity_count="$(plutil -extract system-entities raw - <<<"$attach_info")"
MOUNT=""
for ((i = 0; i < entity_count; i++)); do
    if MOUNT="$(plutil -extract "system-entities.$i.mount-point" raw - <<<"$attach_info" 2>/dev/null)"; then
        break
    fi
    MOUNT=""
done
DEVICE="$(attached_device)"
if [ -z "$DEVICE" ] || [ -z "$MOUNT" ] || [ ! -d "$MOUNT/OpenToolbox.app" ]; then
    echo "error: the disk image did not mount" >&2
    exit 1
fi
codesign --verify --deep --strict --verbose=2 "$MOUNT/OpenToolbox.app"
if [ "$SHOULD_NOTARIZE" -eq 1 ]; then
    xcrun stapler validate "$MOUNT/OpenToolbox.app"
fi
diff -r "$APP" "$MOUNT/OpenToolbox.app"
echo "App in the disk image matches $APP"

if ! detach_dmg; then
    echo "error: failed to detach $DMG_PATH before signing" >&2
    exit 1
fi
DEVICE="$(attached_device)"
if [ -n "$DEVICE" ]; then
    echo "error: $DMG_PATH is still attached" >&2
    exit 1
fi
trap - EXIT

if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> Signing $DMG_NAME"
    codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH"
    dmg_sign_info="$(codesign -dvv "$DMG_PATH" 2>&1)"
    if ! grep -q '^Timestamp=' <<<"$dmg_sign_info"; then
        echo "error: secure timestamp missing from signed disk image" >&2
        exit 1
    fi
    dmg_team_id="$(grep -E '^TeamIdentifier=[A-Z0-9]{10}$' <<<"$dmg_sign_info" | head -n 1 | cut -d= -f2 || true)"
    if [ -z "$dmg_team_id" ]; then
        echo "error: valid TeamIdentifier missing from signed disk image" >&2
        exit 1
    fi
    if [ "$dmg_team_id" != "$app_team_id" ]; then
        echo "error: disk image TeamIdentifier ($dmg_team_id) does not match app TeamIdentifier ($app_team_id)" >&2
        exit 1
    fi
    if { [ "$RELEASE_MODE" -eq 1 ] || [ "$SHOULD_NOTARIZE" -eq 1 ]; } && ! grep -q '^Authority=Developer ID Application:' <<<"$dmg_sign_info"; then
        echo "error: notarized and --release builds require a Developer ID Application signature on the disk image" >&2
        exit 1
    fi

    if [ "$SHOULD_NOTARIZE" -eq 1 ]; then
        echo "==> Notarizing $DMG_NAME"
        submit_notarization "$DMG_PATH"
        echo "==> Stapling $DMG_NAME"
        xcrun stapler staple "$DMG_PATH"
        xcrun stapler validate "$DMG_PATH"
        spctl -a -t open --context context:primary-signature -vv "$DMG_PATH"
        hdiutil verify "$DMG_PATH"
    fi
fi

(cd "$DIST" && shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256" && cat "$DMG_NAME.sha256")
echo "==> Done: $DMG_PATH"
