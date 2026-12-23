#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
leaf=930fab8ac927fc8ca9c7ef6b420ae11654e569df
requirement="certificate leaf = H\"$leaf\""

sign() {
    local keychain="${TABLESCRIBE_SIGN_KEYCHAIN:?Запустите скрипт через with-release-identity.sh.}"
    codesign --force --keychain "$keychain" --sign "$leaf" "$@"
}

verify_app() {
    codesign --verify --deep --strict "$1"
    codesign --verify -R="$requirement" "$1"
}

sign_app() {
    local app="$1"
    local sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/Current"
    sign --preserve-metadata=entitlements,flags,runtime "$sparkle/Autoupdate"
    sign --preserve-metadata=entitlements,flags,runtime "$sparkle/Updater.app"
    sign --preserve-metadata=entitlements,flags,runtime "$sparkle/XPCServices/Downloader.xpc"
    sign --preserve-metadata=entitlements,flags,runtime "$sparkle/XPCServices/Installer.xpc"
    sign --preserve-metadata=entitlements,flags,runtime "${sparkle%/Versions/Current}"
    sign "$app"
    verify_app "$app"
}

case "${1:-}" in
    --verify) verify_app "$2" ;;
    --app) sign_app "$2" ;;
    --image)
        sign "$2"
        codesign --verify -R="$requirement" "$2"
        ;;
    --package)
        app="$root/dist/TableScribe.app"
        identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
        test "$identifier" = local.tablescribe.desktop
        sign_app "$app"
        "$root/scripts/make-dmg.sh" --sign
        python3 "$root/scripts/prepare-updates.py" --notes "$2"
        ;;
    *) echo 'Использование: sign-release.sh --package <релизноуты>' >&2; exit 2 ;;
esac
