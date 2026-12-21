#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d /tmp/macmix-audio-focus.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
xcrun swiftc MacMix/Audio/BluetoothAudioProfile.swift MacMix/Features/AutoDucking/AutoDucking.swift tests/AudioFocusTests.swift -o "$dir/tests"
"$dir/tests"
