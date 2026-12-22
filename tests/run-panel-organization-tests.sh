#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$(mktemp -d /tmp/macmix-panel-organization.XXXXXX)"
trap 'rm -rf "$dir"' EXIT
xcrun swiftc -parse-as-library MacMix/Audio/PanelItemOrganization.swift tests/PanelOrganizationTests.swift -o "$dir/tests"
"$dir/tests"
