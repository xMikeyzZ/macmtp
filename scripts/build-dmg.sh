#!/bin/sh
# Builds build/MacMTP-<version>.dmg for Apple silicon and Intel.
set -eu
cd "$(dirname "$0")/.."
scripts/build-app.sh release universal
version=$(plutil -extract CFBundleShortVersionString raw App/Resources/Info.plist)
dmg=$PWD/build/MacMTP-$version.dmg
work=$(mktemp -d)
volume=
trap '[ -z "$volume" ] || hdiutil detach -quiet -force "$volume" || true; rm -rf "$work"' EXIT

mkdir -p "$work/root/.background"
ditto build/MacMTP.app "$work/root/MacMTP.app"
ln -s /Applications "$work/root/Applications"
swift scripts/dmg-background.swift "$work/1x.png" 1
swift scripts/dmg-background.swift "$work/2x.png" 2
tiffutil -cathidpicheck "$work/1x.png" "$work/2x.png" -out "$work/root/.background/background.tiff" >/dev/null 2>&1

hdiutil create -quiet -volname MacMTP -srcfolder "$work/root" -fs HFS+ -format UDRW "$work/rw.dmg"
volume=$(hdiutil attach -readwrite -noverify -noautoopen "$work/rw.dmg" | sed -n 's|.*\(/Volumes/.*\)|\1|p')
swift scripts/dmg-layout.swift "$volume"
rm -rf "$volume/.fseventsd"
hdiutil detach -quiet "$volume"
volume=
rm -f "$dmg"
hdiutil convert -quiet "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$dmg"
echo "Built $dmg"
