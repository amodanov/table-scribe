#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

app="dist/TableScribe.app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
dmg="TableScribe-$version-arm64.dmg"
stage="$(mktemp -d "${TMPDIR:-/tmp}/tablescribe-dmg.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT

codesign --verify --deep --strict "$app"
ditto "$app" "$stage/TableScribe.app"
ln -s /Applications "$stage/Applications"

cd dist
hdiutil create -ov -format UDZO -volname TableScribe -srcfolder "$stage" "$dmg"
if [[ "${1:-}" == --sign ]]; then
    bash ../scripts/sign-release.sh --image "$dmg"
fi
hdiutil verify "$dmg"
shasum -a 256 "$dmg" > "$dmg.sha256"
shasum -a 256 -c "$dmg.sha256"
