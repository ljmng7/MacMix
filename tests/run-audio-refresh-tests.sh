#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d /tmp/macmix-refresh-tests.XXXXXX)"
trap 'rm -rf "$test_dir"' EXIT

# Compile live app rows without starting the audio runtime.
python3 - "$test_dir/OutputAppsState.swift" <<'PY'
from pathlib import Path
import sys
source = Path("MacMix/Audio/AudioModel.swift").read_text()
start = source.index("@MainActor\n@Observable\nfinal class OutputAppsState")
end = source.index("@MainActor\n@Observable\nfinal class AudioAppBlacklistState", start)
Path(sys.argv[1]).write_text("import Observation\n" + source[start:end])
PY
xcrun swiftc -parse-as-library -module-cache-path "${MACMIX_MODULE_CACHE:-$test_dir/ModuleCache}" \
    MacMix/Audio/AudioModels.swift "$test_dir/OutputAppsState.swift" \
    MacMix/Features/Scenes/{AudioSceneModels,SceneIconDevices}.swift \
    tests/AudioRefreshTests.swift -o "$test_dir/tests"
"$test_dir/tests"
