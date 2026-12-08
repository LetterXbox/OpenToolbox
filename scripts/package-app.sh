#!/usr/bin/env bash
# Builds a universal OpenToolbox.app and its release disk image.
#
# Usage: scripts/package-app.sh [--release | --skip-notarize] <version> [build-number]
# Environment (optional for local ad-hoc builds; required for --release):
#   OPENTOOLBOX_SIGN_IDENTITY   Developer ID Application identity name or SHA-1 hash
#   OPENTOOLBOX_NOTARY_PROFILE  xcrun notarytool Keychain profile name
# Output: .build/release-app/dist/OpenToolbox.app and OpenToolbox-<version>-macOS-universal.dmg (+ .sha256)
set -euo pipefail

usage() {
    echo "usage: scripts/package-app.sh [--release | --skip-notarize] <version> [build-number]" >&2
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

[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
VERSION="$1"
BUILD_NUMBER="${2:-1}"

case "$VERSION" in
    -*)
        echo "error: option $VERSION must appear before <version>" >&2
        usage
        ;;
esac
case "$BUILD_NUMBER" in
    -*)
        echo "error: option $BUILD_NUMBER must appear before <version>" >&2
        usage
        ;;
esac

if [ "$RELEASE_MODE" -eq 1 ] && [ "$SKIP_NOTARIZE" -eq 1 ]; then
    echo "error: --release and --skip-notarize cannot be combined" >&2
    exit 1
fi
if ! [[ "$VERSION" =~ ^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(-(alpha|beta|rc)\.[1-9][0-9]{0,3})?$ ]]; then
    echo "error: version must look like 0.4.0, or 0.4.0-beta.1 for a test build (alpha, beta or rc)" >&2
    exit 1
fi
if ! [[ "$BUILD_NUMBER" =~ ^[1-9][0-9]{0,8}(\.[0-9]{1,9}){0,2}$ ]]; then
    echo "error: build number must be a positive integer or dotted numeric version (for example 1 or 20)" >&2
    exit 1
fi

SIGN_IDENTITY="${OPENTOOLBOX_SIGN_IDENTITY:-}"
NOTARY_PROFILE="${OPENTOOLBOX_NOTARY_PROFILE:-}"
if [ "$SIGN_IDENTITY" = "-" ]; then
    echo "error: leave OPENTOOLBOX_SIGN_IDENTITY unset for an ad-hoc build instead of setting '-'" >&2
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

BUNDLE_ID="io.github.letterxbox.OpenToolbox"
MIN_MACOS="15.0"
MIN_MACOS_PATTERN="${MIN_MACOS//./\\.}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENTITLEMENTS="$ROOT/scripts/OpenToolbox.entitlements"
WORK="$ROOT/.build/release-app"
DERIVED="$WORK/DerivedData"
DIST="$WORK/dist"
PRODUCTS="$DERIVED/Build/Products/Release"
APP="$DIST/OpenToolbox.app"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SDK_PATTERN="${SDK_VERSION//./\\.}"

if [ ! -f "$ENTITLEMENTS" ]; then
    echo "error: missing entitlements file at $ENTITLEMENTS" >&2
    exit 1
fi
plutil -lint "$ENTITLEMENTS" >/dev/null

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
fi

submit_notarization() {
    local artifact="$1"
    local result_json="$WORK/notary-result.json"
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

rm -rf "$WORK"
mkdir -p "$DIST"

echo "==> Building Release (arm64 + x86_64)"
xcodebuild \
    -scheme OpenToolbox \
    -configuration Release \
    -sdk macosx \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "$DERIVED" \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    build

echo "==> Checking resource bundle accessors"
accessors=()
while IFS= read -r file; do accessors+=("$file"); done < <(
    find "$DERIVED/Build/Intermediates.noindex" -path '*Release*' -name resource_bundle_accessor.swift)
if [ "${#accessors[@]}" -lt 2 ]; then
    echo "error: expected resource accessors for OpenToolboxCore and OpenToolboxApp, found ${#accessors[@]}" >&2
    exit 1
fi
for file in "${accessors[@]}"; do
    if ! grep -q 'Bundle.main.resourceURL' "$file"; then
        echo "error: $file does not look in Bundle.main.resourceURL" >&2
        exit 1
    fi
done

echo "==> Assembling $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
ditto "$PRODUCTS/OpenToolbox" "$APP/Contents/MacOS/OpenToolbox"

for arch in arm64 x86_64; do
    linked="$(vtool -arch "$arch" -show-build "$APP/Contents/MacOS/OpenToolbox")"
    if ! grep -Eq '^ *platform MACOS$' <<<"$linked" || ! grep -Eq "^ *minos $MIN_MACOS_PATTERN\$" <<<"$linked"; then
        echo "error: the linked $arch slice does not target macOS $MIN_MACOS:" >&2
        echo "$linked" >&2
        exit 1
    fi
done

# Frameworks that first shipped after the deployment target must be weakly linked, or the
# app won't launch on older macOS.
for framework in FoundationModels; do
    for arch in arm64 x86_64; do
        commands="$(otool -arch "$arch" -l "$APP/Contents/MacOS/OpenToolbox" | grep -B2 "/$framework.framework/" | grep ' cmd ' || true)"
        if [ -n "$commands" ] && grep -qv 'LC_LOAD_WEAK_DYLIB' <<<"$commands"; then
            echo "error: the $arch slice links $framework strongly; it must be weak for macOS $MIN_MACOS" >&2
            exit 1
        fi
    done
done

# SwiftPM records the deployment target as the executable's SDK version, which makes
# macOS draw the app in its old-SDK compatibility style. Record the SDK it was built with.
vtool -set-build-version macos "$MIN_MACOS" "$SDK_VERSION" -replace \
    -output "$WORK/OpenToolbox.retagged" "$APP/Contents/MacOS/OpenToolbox"
mv "$WORK/OpenToolbox.retagged" "$APP/Contents/MacOS/OpenToolbox"

bundles=0
for bundle in "$PRODUCTS"/*.bundle; do
    [ -e "$bundle" ] || continue
    ditto "$bundle" "$APP/Contents/Resources/$(basename "$bundle")"
    bundles=$((bundles + 1))
done
if [ "$bundles" -lt 2 ]; then
    echo "error: expected at least 2 resource bundles in $PRODUCTS, found $bundles" >&2
    exit 1
fi

if [ ! -f "$APP/Contents/Resources/OpenToolbox_OpenToolboxCore.bundle/Contents/Resources/zstd-LICENSE.txt" ]; then
    echo "error: zstd-LICENSE.txt is missing from the packaged OpenToolboxCore resource bundle" >&2
    exit 1
fi

echo "==> App icon"
iconutil -c icns "$ROOT/Design/AppIcon/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>OpenToolbox</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>OpenToolbox</string>
    <key>CFBundleDisplayName</key><string>OpenToolbox</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>OpenToolbox contributors. Licensed under GPL-3.0.</string>
    <key>NSDesktopFolderUsageDescription</key><string>OpenToolbox opens files you choose and writes results to the output folder you pick.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>OpenToolbox opens files you choose and writes results to the output folder you pick.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>OpenToolbox opens files you choose and writes results to the output folder you pick.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>OpenToolbox opens files you choose on external drives.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>OpenToolbox opens files you choose on network drives.</string>
    <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoadsInWebContent</key><true/></dict>
    <key>NSSpeechRecognitionUsageDescription</key><string>Transcribe turns speech in the files you choose into text on this Mac.</string>
    <key>NSMicrophoneUsageDescription</key><string>Record Audio and Record Screen record from the microphone you choose.</string>
    <key>NSLocationUsageDescription</key><string>Wi-Fi Password uses Location Services only to read the name of the Wi-Fi network this Mac is joined to.</string>
    <key>NSLocationWhenInUseUsageDescription</key><string>Wi-Fi Password uses Location Services only to read the name of the Wi-Fi network this Mac is joined to.</string>
    <key>NSLocalNetworkUsageDescription</key><string>Local Network &amp; DNS scans your local network for Bonjour services when you click Scan Local Network.</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

unexpected_macho=()
while IFS= read -r -d '' candidate; do
    if [ "$candidate" = "$APP/Contents/MacOS/OpenToolbox" ]; then
        continue
    fi
    if file -b "$candidate" | grep -q 'Mach-O'; then
        unexpected_macho+=("$candidate")
    fi
done < <(find "$APP/Contents" -type f -print0)
if [ "${#unexpected_macho[@]}" -gt 0 ]; then
    echo "error: unexpected nested Mach-O binaries found inside $APP; sign them explicitly before signing the app bundle:" >&2
    printf '  %s\n' "${unexpected_macho[@]}" >&2
    exit 1
fi

if [ -n "$SIGN_IDENTITY" ]; then
    echo "==> Signing $APP (Hardened Runtime)"
    codesign --force --options runtime --timestamp \
        --entitlements "$ENTITLEMENTS" \
        --sign "$SIGN_IDENTITY" \
        "$APP"
    codesign --verify --deep --strict --verbose=2 "$APP"

    sign_info="$(codesign -dvv "$APP" 2>&1)"
    if ! grep -Eq '^CodeDirectory .*flags=.*\bruntime\b' <<<"$sign_info"; then
        echo "error: Hardened Runtime flag missing from signed app" >&2
        exit 1
    fi
    if ! grep -q '^Timestamp=' <<<"$sign_info"; then
        echo "error: secure timestamp missing from signed app" >&2
        exit 1
    fi
    if ! grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' <<<"$sign_info"; then
        echo "error: valid TeamIdentifier missing from signed app" >&2
        exit 1
    fi
    if { [ "$RELEASE_MODE" -eq 1 ] || [ "$SHOULD_NOTARIZE" -eq 1 ]; } && ! grep -q '^Authority=Developer ID Application:' <<<"$sign_info"; then
        echo "error: notarized and --release builds require a Developer ID Application signing certificate" >&2
        exit 1
    fi

    entitlements_out="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null)"
    for key in com.apple.security.device.audio-input com.apple.security.personal-information.location; do
        escaped_key="${key//./\\.}"
        value="$(plutil -extract "$escaped_key" raw - <<<"$entitlements_out" 2>/dev/null || true)"
        if [ "$value" != "true" ]; then
            echo "error: signed app is missing required entitlement $key=true" >&2
            exit 1
        fi
    done

    if [ "$SHOULD_NOTARIZE" -eq 1 ]; then
        echo "==> Notarizing $APP"
        APP_ZIP="$WORK/OpenToolbox.zip"
        rm -f "$APP_ZIP"
        ditto -c -k --keepParent "$APP" "$APP_ZIP"
        submit_notarization "$APP_ZIP"
        rm -f "$APP_ZIP"

        echo "==> Stapling $APP"
        xcrun stapler staple "$APP"
        xcrun stapler validate "$APP"
        codesign --verify --deep --strict --verbose=2 "$APP"
        spctl -a -t exec -vv "$APP"
    fi
else
    echo "==> Ad-hoc signing (set OPENTOOLBOX_SIGN_IDENTITY and OPENTOOLBOX_NOTARY_PROFILE for a release build)"
    codesign --force --sign - --timestamp=none "$APP"
    codesign --verify --deep --strict --verbose=2 "$APP"
fi

echo "==> Architectures, deployment target and SDK"
lipo -archs "$APP/Contents/MacOS/OpenToolbox"
for arch in arm64 x86_64; do
    echo "-- $arch"
    build="$(vtool -arch "$arch" -show-build "$APP/Contents/MacOS/OpenToolbox")"
    echo "$build" | grep -E 'platform|minos|sdk'
    if ! grep -Eq "^ *minos $MIN_MACOS_PATTERN\$" <<<"$build" || ! grep -Eq "^ *sdk $SDK_PATTERN\$" <<<"$build"; then
        echo "error: $arch slice must record minos $MIN_MACOS and sdk $SDK_VERSION" >&2
        exit 1
    fi
done

if [ "$RELEASE_MODE" -eq 1 ]; then
    "$ROOT/scripts/make-dmg.sh" --release "$VERSION"
elif [ "$SKIP_NOTARIZE" -eq 1 ]; then
    "$ROOT/scripts/make-dmg.sh" --skip-notarize "$VERSION"
else
    "$ROOT/scripts/make-dmg.sh" "$VERSION"
fi
