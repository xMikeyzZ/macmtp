#!/bin/sh
# Builds build/MacMTP.app. Needs Xcode, because the Command Line Tools can't compile the icon.
# Usage: scripts/build-app.sh [debug|release]
set -eu
cd "$(dirname "$0")/.."
config=${1:-release}
app=build/MacMTP.app

if ! xcrun --find actool >/dev/null 2>&1; then
    echo "Xcode is needed to build the app. If it is installed, select it with: sudo xcode-select -s /Applications/Xcode.app" >&2
    exit 1
fi

swift build --package-path App -c "$config" --product MacMTP
bin=$(swift build --package-path App -c "$config" --show-bin-path)

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/MacMTP" "$app/Contents/MacOS/"
cp App/Resources/Info.plist "$app/Contents/"
xcrun actool App/Resources/Assets.xcassets App/Resources/AppIcon.icon --compile "$app/Contents/Resources" \
    --platform macosx --minimum-deployment-target 14.0 --app-icon AppIcon --accent-color AccentColor \
    --output-partial-info-plist build/icon.plist --errors --warnings --output-format human-readable-text >/dev/null
rm -f build/icon.plist
[ -f "$app/Contents/Resources/Assets.car" ] || { echo "The icon could not be compiled." >&2; exit 1; }

# Signed for this Mac only. Sharing the app with others needs a Developer ID and notarization.
codesign --force --sign - "$app"
echo "Built $app"
