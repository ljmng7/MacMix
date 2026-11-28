import Foundation

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    precondition(condition(), message)
}

let intent = OutputRouteIntent(revision: 7, routeGeneration: 3, deviceUID: "headphones", processedAudioObjectIDs: [11, 22])

// The selector must never be held up by the absence of a mixer.
func testNoSubscribersIsAlreadyReleased() async {
    let release = await MainActor.run { OutputRouteIntentPublisher().publish(intent) }
    check(release.state == .released, "nothing to release without subscribers")
    let waited = await release.wait(timeoutNanoseconds: 1_000_000)
    check(waited == .released, "wait returns at once")
}

func testEverySubscriberMustRelease() async {
    let received = ReceivedIntents()
    let release = await MainActor.run {
        let publisher = OutputRouteIntentPublisher()
        publisher.subscribe { intent, release in received.append(intent); release.resolve(released: true) }
        publisher.subscribe { intent, _ in received.append(intent) }
        return publisher.publish(intent)
    }
    check(received.values == [intent, intent], "every subscriber gets the same intent")
    check(release.state == .pending, "one subscriber still holds the old route")
    release.resolve(released: true)
    check(release.state == .released, "released once every subscriber let go")
    release.resolve(released: false)
    check(release.state == .released, "a late verdict cannot change a resolved release")
}

// A failed or superseded teardown only skips the grace; it never vetoes.
func testAbandonWins() {
    let release = OutputRouteRelease(subscriberCount: 2)
    release.resolve(released: false)
    check(release.state == .abandoned, "first abandonment resolves the release")
    release.resolve(released: true)
    check(release.state == .abandoned, "later releases do not undo it")
}

func testWaitIsBounded() async {
    let release = OutputRouteRelease(subscriberCount: 1)
    let started = DispatchTime.now().uptimeNanoseconds
    let state = await release.wait(timeoutNanoseconds: 30_000_000, pollNanoseconds: 5_000_000)
    let waited = DispatchTime.now().uptimeNanoseconds - started
    check(state == .pending, "an unanswered release times out as pending")
    check(waited >= 30_000_000 && waited < 1_000_000_000, "the wait stops at its budget")

    let clock = FakeClock(step: 60)
    let fake = OutputRouteRelease(subscriberCount: 1)
    let fakeState = await fake.wait(timeoutNanoseconds: 100, pollNanoseconds: 1, now: { clock.next() })
    check(fakeState == .pending, "the budget follows the supplied clock")
}

func testWaitSeesResolutionFromAnotherThread() async {
    let release = OutputRouteRelease(subscriberCount: 1)
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(20)) { release.resolve(released: true) }
    let started = DispatchTime.now().uptimeNanoseconds
    let state = await release.wait(timeoutNanoseconds: 2_000_000_000, pollNanoseconds: 2_000_000)
    check(state == .released, "a release from the mixer's queue ends the wait")
    check(DispatchTime.now().uptimeNanoseconds - started < 1_000_000_000, "the wait ends early once released")
}

func testGraceStaysInsideTheBudget() {
    let budget = OutputSwitchWritePolicy.releaseBudgetNanoseconds
    let grace = OutputSwitchWritePolicy.releaseGraceNanoseconds
    check(grace < budget, "grace fits inside the budget")
    check(OutputSwitchWritePolicy.graceBeforeWrite(after: .released, elapsedNanoseconds: 0) == grace, "full grace after a quick release")
    check(OutputSwitchWritePolicy.graceBeforeWrite(after: .released, elapsedNanoseconds: budget - 10) == 10, "grace is cut to the budget")
    check(OutputSwitchWritePolicy.graceBeforeWrite(after: .released, elapsedNanoseconds: budget + 10) == 0, "no grace past the budget")
    check(OutputSwitchWritePolicy.graceBeforeWrite(after: .pending, elapsedNanoseconds: 0) == 0, "a timed-out wait writes at once")
    check(OutputSwitchWritePolicy.graceBeforeWrite(after: .abandoned, elapsedNanoseconds: 0) == 0, "an abandoned release writes at once")
}

final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time: UInt64 = 0
    private let step: UInt64
    init(step: UInt64) { self.step = step }
    func next() -> UInt64 { lock.lock(); defer { lock.unlock() }; time += step; return time }
}

final class ReceivedIntents: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [OutputRouteIntent] = []
    func append(_ intent: OutputRouteIntent) { lock.lock(); stored.append(intent); lock.unlock() }
    var values: [OutputRouteIntent] { lock.lock(); defer { lock.unlock() }; return stored }
}

@main struct Tests {
    static func main() async {
        await testNoSubscribersIsAlreadyReleased()
        await testEverySubscriberMustRelease()
        testAbandonWins()
        await testWaitIsBounded()
        await testWaitSeesResolutionFromAnotherThread()
        testGraceStaysInsideTheBudget()
        print("Output route intent: no subscribers, all must release, abandon wins, bounded wait, cross-thread release and grace budget passed")
    }
}
