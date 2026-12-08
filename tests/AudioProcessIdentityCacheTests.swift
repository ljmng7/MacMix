import Foundation

@main struct AudioProcessIdentityCacheTests {
    @MainActor static func main() {
        let cache = AudioProcessIdentityCache<String>(lifetime: 10)
        var resolutions = 0
        for tick in 0..<1000 {
            let now = Double(tick) * 0.01
            if cache.value(for: 1, pid: 10, bundleID: "music", now: now) == nil {
                resolutions += 1
                cache.insert("Music", for: 1, pid: 10, bundleID: "music", now: now)
            }
        }
        precondition(resolutions == 1)
        precondition(cache.value(for: 1, pid: 10, bundleID: "music", now: 10) == nil)
        cache.insert("Music", for: 1, pid: 10, bundleID: "music", now: 10)
        precondition(cache.value(for: 1, pid: 11, bundleID: "music", now: 11) == nil)
        cache.insert("New owner", for: 1, pid: 11, bundleID: "music", now: 11)
        precondition(cache.value(for: 1, pid: 11, bundleID: "browser", now: 12) == nil)
        cache.insert("Browser", for: 2, pid: 20, bundleID: "browser", now: 12)
        cache.retain(objectIDs: [])
        precondition(cache.value(for: 2, pid: 20, bundleID: "browser", now: 12) == nil)
        cache.insert("Daemon", for: 3, pid: 30, bundleID: "daemon", now: 12, lifetime: 2)
        if case .hit(let value) = cache.lookup(for: 3, now: 13) { precondition(value == "Daemon") }
        else { preconditionFailure("Expected cache hit before short lifetime expiry") }
        if case .expired(let pid, let bundleID, let value) = cache.lookup(for: 3, now: 14) {
            precondition(pid == 30 && bundleID == "daemon" && value == "Daemon")
        } else { preconditionFailure("Expected expired entry metadata after short lifetime") }
        cache.insert("App", for: 4, pid: 40, bundleID: "app", now: 14, lifetime: 10)
        cache.insert("Ignored", for: 5, pid: 50, bundleID: "helper", now: 14, lifetime: 15)
        cache.removeAll { $0 == "Ignored" }
        if case .hit(let value) = cache.lookup(for: 4, now: 15) { precondition(value == "App") }
        else { preconditionFailure("Expected positive entry retained after selective invalidation") }
        if case .miss = cache.lookup(for: 5, now: 15) {}
        else { preconditionFailure("Expected ignored entry removed after selective invalidation") }
        cache.removeAll()
        if case .miss = cache.lookup(for: 4, now: 15) {}
        else { preconditionFailure("Expected full cache clear after removeAll") }
        print("Audio identity cache: 1,000 stable lookups -> 1 resolution; expiry, PID reuse, bundle change and removal passed.")
    }
}
