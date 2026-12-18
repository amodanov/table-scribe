#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/tablescribe-tests.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/home" .build/test-module-cache
swiftc -swift-version 5 -D TABLE_SCRIBE_TEST_BUILD -module-cache-path .build/test-module-cache \
    Sources/TableScribe/Core/*.swift \
    Sources/TableScribe/App/{WhisperFileTranscriber,HALInput,NativeAudioRecorder}.swift \
    tests/discord/{recognition,setup,startup,chronicle}.swift tests/characters/main.swift -o "$work/characters"
CFFIXED_USER_HOME="$work/home" "$work/characters"
swiftc -swift-version 5 -module-cache-path .build/test-module-cache \
    Sources/TableScribe/Core/UpdateCoordinator.swift tests/updates/main.swift -o "$work/updates"
CFFIXED_USER_HOME="$work/home" "$work/updates"
