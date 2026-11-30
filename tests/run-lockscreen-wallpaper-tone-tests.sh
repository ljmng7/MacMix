#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/macmix-wallpaper-tone-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "${MACMIX_MODULE_CACHE:-${TMPDIR:-/tmp}/macmix-test-module-cache}" \
  "$ROOT/MacMix/Features/NowPlaying/LockScreen/LockScreenWallpaperTone.swift" \
  "$ROOT/tests/LockScreenWallpaperToneTests.swift" \
  -o "$TEST_DIR/tests"
"$TEST_DIR/tests"
