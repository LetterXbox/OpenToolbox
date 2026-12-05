#!/usr/bin/env bash
# Builds an unsigned (ad-hoc signed) universal OpenToolbox.app and its release disk image.
#
# Usage: scripts/package-app.sh <version> [build-number]
# Output: .build/release-app/dist/OpenToolbox.app and OpenToolbox-<version>-macOS-universal.dmg (+ .sha256)
set -euo pipefail

VERSION="${1:?usage: scripts/package-app.sh <version> [build-number]}"
BUILD_NUMBER="${2:-1}"
if ! [[ "$VERSION" =~ ^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}(-(alpha|beta|rc)\.[1-9][0-9]{0,3})?$ ]]; then
    echo "error: version must look like 0.4.0, or 0.4.0-beta.1 for a test build (alpha, beta or rc)" >&2
    exit 1
fi
BUNDLE_ID="io.github.letterxbox.OpenToolbox"
MIN_MACOS="15.0"
MIN_MACOS_PATTERN="${MIN_MACOS//./\\.}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.build/release-app"
DERIVED="$WORK/DerivedData"
DIST="$WORK/dist"
PRODUCTS="$DERIVED/Build/Products/Release"
APP="$DIST/OpenToolbox.app"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SDK_PATTERN="${SDK_VERSION//./\\.}"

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

echo "==> Ad-hoc signing"
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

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

"$ROOT/scripts/make-dmg.sh" "$VERSION"
