#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/macmix-panel-reveal-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
MODULE_CACHE="${MACMIX_MODULE_CACHE:-$TEST_DIR/ModuleCache}"
xcrun swiftc -parse-as-library -module-cache-path "$MODULE_CACHE" \
  "$ROOT/MacMix/App/PanelSwipeActions.swift" \
  "$ROOT/MacMix/App/PanelPinSections.swift" \
  "$ROOT/MacMix/App/PanelReveal.swift" \
  "$ROOT/tests/PanelRevealTests.swift" \
  -o "$TEST_DIR/tests"
"$TEST_DIR/tests"
