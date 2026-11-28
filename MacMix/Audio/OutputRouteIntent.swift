import CoreAudio
import Foundation

/// The output the user picked, published before the system default is written.
///
/// Device selection and the per-app mixer used to form a loop: selection waited
/// for the mixer to report `.applied` before it would switch, and gave up when
/// the mixer failed. Now the selector only publishes this intent. The mixer
/// subscribes, mutes and retires its own graph, and rebuilds on the new device
/// when the route change lands, exactly as it does for a switch made outside
/// MacMix. Selection never depends on the mixer's verdict.
nonisolated struct OutputRouteIntent: Sendable, Equatable {
    let revision: UInt64
    let routeGeneration: UInt64
    let deviceUID: String
    /// Processes whose audio MacMix is currently changing (volume, EQ, routing).
    /// Subscribers mute these before the old graph comes down, so they never
    /// play unprocessed on the new device.
    let processedAudioObjectIDs: [AudioObjectID]
}

/// A one-shot "the old route is free" signal from the intent's subscribers.
///
/// The selector waits on it for at most `OutputSwitchWritePolicy.releaseBudget`
/// and then writes anyway: keeping the old Bluetooth-backed aggregate alive
/// during the write lets Bluetooth reclaim the route, so a short wait is worth
/// it, but a slow or failed teardown must never block the user's switch.
nonisolated final class OutputRouteRelease: @unchecked Sendable {
    enum State: Sendable, Equatable {
        case pending
        /// Every subscriber released the old route.
        case released
        /// A subscriber could not release in time or was superseded. The switch
        /// still goes ahead; this only skips the post-release grace.
        case abandoned
    }

    private let lock = NSLock()
    private var outstanding: Int
    private var resolved: State

    init(subscriberCount: Int) {
        outstanding = max(0, subscriberCount)
        resolved = subscriberCount > 0 ? .pending : .released
    }

    var state: State {
        lock.lock(); defer { lock.unlock() }
        return resolved
    }

    /// Called once per subscriber, from any thread. The first abandonment wins;
    /// otherwise the release completes when every subscriber has released.
    func resolve(released: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard resolved == .pending else { return }
        if !released {
            resolved = .abandoned
            return
        }
        outstanding -= 1
        if outstanding <= 0 { resolved = .released }
    }

    /// Returns the state once resolved, or `.pending` when the budget runs out.
    func wait(timeoutNanoseconds: UInt64,
              pollNanoseconds: UInt64 = 10_000_000,
              now: @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) async -> State {
        let deadline = now() &+ timeoutNanoseconds
        while true {
            let current = state
            if current != .pending { return current }
            let time = now()
            guard time < deadline else { return .pending }
            try? await Task.sleep(nanoseconds: min(pollNanoseconds, deadline - time))
        }
    }
}

/// How long the selector holds the default-output write for the old graph.
nonisolated enum OutputSwitchWritePolicy {
    /// Upper bound on the whole hold, grace included.
    static let releaseBudgetNanoseconds: UInt64 = 300_000_000
    /// After the old graph lets go, give the HAL a moment before writing.
    static let releaseGraceNanoseconds: UInt64 = 80_000_000

    /// Extra delay before the write, once waiting for the release has ended.
    static func graceBeforeWrite(after state: OutputRouteRelease.State, elapsedNanoseconds: UInt64) -> UInt64 {
        guard state == .released else { return 0 }
        let remaining = releaseBudgetNanoseconds > elapsedNanoseconds
            ? releaseBudgetNanoseconds - elapsedNanoseconds : 0
        return min(releaseGraceNanoseconds, remaining)
    }
}

/// Fans an intent out to subscribers. The publisher owns no audio state, so
/// the selector depends only on this, never on the mixer.
@MainActor
final class OutputRouteIntentPublisher {
    typealias Subscriber = @Sendable (OutputRouteIntent, OutputRouteRelease) -> Void
    private var subscribers: [Subscriber] = []

    func subscribe(_ subscriber: @escaping Subscriber) {
        subscribers.append(subscriber)
    }

    /// Delivers the intent and returns the combined release signal. With no
    /// subscribers the route is already free.
    func publish(_ intent: OutputRouteIntent) -> OutputRouteRelease {
        let release = OutputRouteRelease(subscriberCount: subscribers.count)
        for subscriber in subscribers { subscriber(intent, release) }
        return release
    }
}
