#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/macmix-watchdog-tests.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT

python3 - "$ROOT" "$TEST_DIR" <<'PY'
from pathlib import Path
import sys

root, out = map(Path, sys.argv[1:])
mixer = (root / "MacMix/Audio/AppAudioMixer.swift").read_text()
watchdog = mixer[mixer.index("nonisolated final class MixerLifecycleWatchdog:"):]

harness = r'''
import Foundation

enum AtomicLoadOrdering { case acquiring }
enum AtomicStoreOrdering { case releasing }

final class ManagedAtomic<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func load(ordering: AtomicLoadOrdering) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func store(_ desired: Value, ordering: AtomicStoreOrdering) {
        lock.lock()
        value = desired
        lock.unlock()
    }
}

''' + watchdog + r'''

func expect(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

let stalls = Box<[MixerLifecycleWatchdog.Event]>([])
let recoveries = Box<[MixerLifecycleWatchdog.Event]>([])
let sec: UInt64 = 1_000_000_000

let watchdog = MixerLifecycleWatchdog(
    stallThreshold: 5.0,
    repeatInterval: 15.0,
    onStall: { event in stalls.withLock { $0.append(event) } },
    onRecover: { event in recoveries.withLock { $0.append(event) } }
)

// 1. Fast operation does not trigger stall or recovery.
let t0: UInt64 = 100 * sec
let fastToken = watchdog.begin(phase: "reconcile", stage: "reconcile", revision: 1, targetCount: 2, now: t0)
watchdog.poll(now: t0 + 4 * sec)
watchdog.end(fastToken, now: t0 + 4 * sec + 500_000_000)
watchdog.poll(now: t0 + 20 * sec)
expect(!watchdog.isStalled, "fast op must not stall")
expect(stalls.withLock { $0.isEmpty }, "fast op must not emit stall")
expect(recoveries.withLock { $0.isEmpty }, "fast op must not emit recovery")

// 2. Stalled operation reports stall at threshold, backs off repeat interval, and recovers on end.
let t1: UInt64 = 200 * sec
let stalledToken = watchdog.begin(phase: "transition", stage: "start", revision: 42, targetCount: 6, now: t1)
watchdog.updateStage("engine_create", token: stalledToken)
watchdog.poll(now: t1 + 4 * sec)
expect(!watchdog.isStalled, "must not stall before threshold")

watchdog.poll(now: t1 + 5 * sec)
expect(watchdog.isStalled, "must mark stalled at threshold")
expect(stalls.withLock { $0.count } == 1, "expected 1 stall report")

// Polls before repeatInterval do not spam.
watchdog.poll(now: t1 + 19 * sec)
expect(stalls.withLock { $0.count } == 1, "must not spam before repeatInterval")

watchdog.poll(now: t1 + 20 * sec)
expect(stalls.withLock { $0.count } == 2, "expected 2nd stall report at +15s")

// Backoff doubles to 30s (capped at 2 * repeatInterval).
watchdog.poll(now: t1 + 49 * sec)
expect(stalls.withLock { $0.count } == 2, "expected 30s backoff before 3rd report")
watchdog.poll(now: t1 + 50 * sec)
expect(stalls.withLock { $0.count } == 3, "expected 3rd stall report at +30s")

watchdog.end(stalledToken, now: t1 + 52 * sec)
expect(!watchdog.isStalled, "isStalled should reset on end")

let stallSnapshot = stalls.withLock { $0 }
expect(stallSnapshot[0].phase == "transition", "wrong phase")
expect(stallSnapshot[0].stage == "engine_create", "wrong stage")
expect(stallSnapshot[0].revision == 42, "wrong revision")
expect(stallSnapshot[0].targetCount == 6, "wrong targetCount")
expect(stallSnapshot[0].elapsedMs == 5000, "expected 5000ms, got \(stallSnapshot[0].elapsedMs)")
expect(stallSnapshot[0].reportCount == 1, "expected reportCount 1")
expect(stallSnapshot[2].reportCount == 3, "expected reportCount 3")

let recoverySnapshot = recoveries.withLock { $0 }
expect(recoverySnapshot.count == 1, "expected exactly 1 recovery event")
expect(recoverySnapshot[0].stage == "engine_create", "recovery stage mismatch")
expect(recoverySnapshot[0].elapsedMs == 52000, "expected 52000ms recovery")
expect(recoverySnapshot[0].reportCount == 3, "recovery reportCount mismatch")

// 3. Stale end token is ignored; idle polls do nothing.
watchdog.poll(now: t1 + 100 * sec)
watchdog.end(stalledToken, now: t1 + 101 * sec)
expect(stalls.withLock { $0.count } == 3, "no extra stalls after end")
expect(recoveries.withLock { $0.count } == 1, "no extra recoveries after stale end")

print("MixerLifecycleWatchdog tests passed")
'''

(out / "main.swift").write_text(harness)
PY

xcrun swiftc -module-cache-path "${MACMIX_MODULE_CACHE:-${TMPDIR:-/tmp}/macmix-test-module-cache}" \
  "$TEST_DIR/main.swift" -o "$TEST_DIR/tests"
"$TEST_DIR/tests"
