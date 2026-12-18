#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."

bash scripts/prepare-sparkle.sh
sparkle="$PWD/.build/sparkle"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
public_key="${TABLESCRIBE_SPARKLE_PUBLIC_KEY:-}"
if [[ -z "$public_key" ]]; then
    public_key="$(swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" scripts/update-key.swift --generate "$sparkle/local-signing-key")"
fi
if ! [[ "$public_key" =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
    echo 'Укажите открытый 32-байтовый ключ Sparkle в TABLESCRIBE_SPARKLE_PUBLIC_KEY.' >&2
    exit 1
fi
build_args=(-c release --arch arm64
    -Xswiftc -F -Xswiftc "$sparkle"
    -Xlinker -F -Xlinker "$sparkle"
    -Xlinker -framework -Xlinker Sparkle
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
swift build "${build_args[@]}" "$@"
build_products="$(swift build "${build_args[@]}" "$@" --show-bin-path)"
npm --prefix discord ci --omit=dev --ignore-scripts --no-audit --no-fund --cache "$PWD/.build/npm-cache"
app="dist/TableScribe.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$build_products/TableScribe" "$app/Contents/MacOS/TableScribe"
strip -S "$app/Contents/MacOS/TableScribe"
rsync -a --delete assets/runtime/ "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/discord"
cp discord/{record,track,speech}.mjs "$app/Contents/Resources/discord/"
rsync -a --delete discord/node_modules/ "$app/Contents/Resources/discord/node_modules/"
cp assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp Sources/TableScribe/Resources/PartyTavern.jpg "$app/Contents/Resources/PartyTavern.jpg"
cp CHANGELOG.md "$app/Contents/Resources/CHANGELOG.md"
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
rsync -a --delete "$sparkle/Sparkle.framework/" "$app/Contents/Frameworks/Sparkle.framework/"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>TableScribe</string>
    <key>CFBundleIdentifier</key>
    <string>local.tablescribe.desktop</string>
    <key>CFBundleName</key>
    <string>TableScribe</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon.icns</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key><string>30</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>TableScribe использует микрофон для записи голосового сэмпла в окне отладки.</string>
    <key>SUFeedURL</key>
    <string>https://github.com/amodanov/table-scribe/releases/latest/download/appcast-arm64.xml</string>
    <key>SUPublicEDKey</key><string>$public_key</string>
    <key>SURequireSignedFeed</key><true/>
    <key>SUVerifyUpdateBeforeExtraction</key><true/>
    <key>SUEnableAutomaticChecks</key><false/>
    <key>SUAutomaticallyUpdate</key><false/>
    <key>SUAllowsAutomaticUpdates</key><false/>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
