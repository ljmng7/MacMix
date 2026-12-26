#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/macmix-card-placement-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "${MACMIX_MODULE_CACHE:-${TMPDIR:-/tmp}/macmix-test-module-cache}" \
  "$ROOT/MacMix/Features/NowPlaying/LockScreen/LockScreenCardPlacement.swift" \
  "$ROOT/tests/LockScreenCardPlacementTests.swift" \
  -o "$TEST_DIR/tests"
"$TEST_DIR/tests"
