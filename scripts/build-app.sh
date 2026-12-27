#!/bin/sh
# Builds build/MacMTP.app. Needs Xcode, because the Command Line Tools can't compile the icon.
# Usage: scripts/build-app.sh [debug|release] [universal]
# "universal" builds for Apple silicon and Intel instead of only for this Mac.
set -eu
cd "$(dirname "$0")/.."
root=$(pwd)
config=${1:-release}
archs=
[ "${2:-}" = universal ] && archs="--arch arm64 --arch x86_64"
app=$root/build/MacMTP.app

if ! xcrun --find actool >/dev/null 2>&1; then
    echo "Xcode is needed to build the app. If it is installed, select it with: sudo xcode-select -s /Applications/Xcode.app" >&2
    exit 1
fi

# shellcheck disable=SC2086 # $archs is several arguments, or none
swift build --package-path App -c "$config" $archs --product MacMTP
bin=$(swift build --package-path App -c "$config" $archs --show-bin-path)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# SwiftPM notes the oldest supported macOS as the SDK. macOS then runs the app with the window design of that
# version, where the sidebar's edge does not line up with the title bar.
xcrun vtool -set-build-version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace \
    -output "$app/Contents/MacOS/MacMTP" "$bin/MacMTP" 2>/dev/null
chmod +x "$app/Contents/MacOS/MacMTP"
cp App/Resources/Info.plist "$app/Contents/"
cp LICENSE THIRD-PARTY-NOTICES.md "$app/Contents/Resources/"
# actool hands the work to a background service, which does not know this folder: only absolute paths are safe.
xcrun actool "$root/App/Resources/Assets.xcassets" "$root/App/Resources/AppIcon.icon" --compile "$app/Contents/Resources" \
    --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon --accent-color AccentColor \
    --output-partial-info-plist "$root/build/icon.plist" --errors --warnings --output-format human-readable-text >/dev/null
rm -f build/icon.plist
[ -f "$app/Contents/Resources/Assets.car" ] || { echo "The icon could not be compiled." >&2; exit 1; }

# Signed for this Mac only. Sharing the app with others needs a Developer ID and notarization.
codesign --force --sign - "$app"
echo "Built $app"
