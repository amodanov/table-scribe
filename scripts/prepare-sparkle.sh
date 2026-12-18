#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
cache=".build/sparkle"
version=2.10.1
expected=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
archive="$cache/distribution.tar.xz"
mkdir -p "$cache"
if [[ ! -f "$archive" ]]; then
    download="$(mktemp "$cache/download.XXXXXXXX")"
    trap 'rm -f "$download"' EXIT
    curl -fL --retry 2 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$download"
    printf '%s  %s\n' "$expected" "$download" | shasum -a 256 -c -
    mv "$download" "$archive"
fi
printf '%s  %s\n' "$expected" "$archive" | shasum -a 256 -c -
if [[ ! -d "$cache/Sparkle.framework" || ! -x "$cache/bin/sign_update" ]] ||
   [[ "$(cat "$cache/version" 2>/dev/null || true)" != "$version" ]]; then
    tar -xf "$archive" -C "$cache"
    printf '%s\n' "$version" > "$cache/version"
fi
