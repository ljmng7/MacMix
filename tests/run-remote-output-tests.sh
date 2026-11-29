#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/macmix-remote-output-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
FLAGS=(-std=gnu17 -O1 -g -Wall -Wextra -Werror -I "$ROOT/MacMix/Audio")
xcrun clang "${FLAGS[@]}" "$ROOT/MacMixAudioOutput/main.c" \
  -framework CoreAudio -framework CoreFoundation -o "$TEST_DIR/MacMixAudioOutput"
xcrun clang "${FLAGS[@]}" -fsanitize=address,undefined \
  "$ROOT/tests/RemoteOutputTests.c" \
  "$ROOT/MacMix/Audio/MacMixRemoteOutput.c" \
  "$ROOT/MacMix/Audio/MacMixAudioIOProc.c" \
  "$ROOT/MacMix/Audio/MacMixPeakLimiter.c" \
  -framework CoreAudio -framework CoreFoundation -o "$TEST_DIR/tests"
"$TEST_DIR/tests" "$TEST_DIR/MacMixAudioOutput"
