#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
# Debug builds have their own name and bundle identifier, so their settings and
# privacy permissions stay apart from the installed release.
APP_NAME="MacMix-Debug"
RELEASE_APP_NAME="MacMix"
# Loggers keep the release subsystem in every build.
LOG_SUBSYSTEM="jazmin.MacMix"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="$ROOT_DIR/build/DerivedData"
APP_BUNDLE="$DERIVED_DATA/Build/Products/Debug/$APP_NAME.app"
APP_BINARY="$APP_BUNDLE/Contents/MacOS/$APP_NAME"

pkill -x "$APP_NAME" >/dev/null 2>&1 || true
# Two mixers tapping the same apps at once is not supported, so quit the release too.
pkill -x "$RELEASE_APP_NAME" >/dev/null 2>&1 || true

xcodebuild \
  -project "$ROOT_DIR/MacMix.xcodeproj" \
  -scheme MacMix \
  -configuration Debug \
  -destination "platform=macOS" \
  -derivedDataPath "$DERIVED_DATA" \
  build

open_app() {
  /usr/bin/open -n "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$LOG_SUBSYSTEM\""
    ;;
  --verify|verify)
    open_app
    sleep 1
    pgrep -x "$APP_NAME" >/dev/null
    ;;
  *)
    echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2
    exit 2
    ;;
esac
