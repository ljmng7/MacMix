//
//  LockScreenStateMonitor.swift
//  MacMix
//

import AppKit
import Observation

/// Tracks whether the login session is showing the lock screen, and whether the
/// displays are awake to show anything on it.
@MainActor
@Observable
final class LockScreenStateMonitor {
    private(set) var isLocked = false
    private(set) var areDisplaysAsleep = false

    @ObservationIgnored private var distributedObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []

    init() {
        let distributed = DistributedNotificationCenter.default()
        distributedObservers = [
            distributed.addObserver(
                forName: Notification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.setLocked(true, source: "notification") }
            },
            distributed.addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.setLocked(false, source: "notification") }
            },
        ]

        let workspace = NSWorkspace.shared.notificationCenter
        let refreshNames: [Notification.Name] = [
            NSWorkspace.sessionDidBecomeActiveNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        workspaceObservers = refreshNames.map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshFromSession() }
            }
        }
        workspaceObservers.append(
            workspace.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.areDisplaysAsleep = true }
            }
        )
        workspaceObservers.append(
            workspace.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.areDisplaysAsleep = false
                    self?.refreshFromSession()
                }
            }
        )

        refreshFromSession()
    }

    deinit {
        let distributed = DistributedNotificationCenter.default()
        distributedObservers.forEach { distributed.removeObserver($0) }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { workspace.removeObserver($0) }
    }

    private func refreshFromSession() {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
            return
        }
        let locked = (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
        setLocked(locked, source: "session")
    }

    private func setLocked(_ locked: Bool, source: String) {
        guard isLocked != locked else {
            return
        }
        isLocked = locked
        DiagnosticLog.shared.record("lock_screen", locked ? "locked" : "unlocked", fields: [
            "source": source])
    }
}
