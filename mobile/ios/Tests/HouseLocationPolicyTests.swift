import Foundation

private func expect(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

@main
struct HouseLocationPolicyTests {
    static func main() {
        // 1. Stop for still-local share A during in-flight Start for share B stops A
        //    without invalidating pending B.
        var lifecycle = HouseLocationLifecycle()
        let genA = lifecycle.beginRequest()
        expect(lifecycle.acceptStart(generation: genA, shareId: "share-A"), "A starts cleanly")

        // User starts B while A is still active locally.
        let genB = lifecycle.beginRequest()
        // Remote/local Stop for still-local A arrives while B Start is in flight.
        expect(lifecycle.handleStop(shareId: "share-A"), "Stop for still-local A stops A locally")
        expect(lifecycle.activeShareId == nil, "activeShareId cleared after stopping A")
        expect(lifecycle.generation == genB, "scoped Stop for A does not advance generation")
        // B's Start response arrives and must be accepted, not rejected as an orphan.
        expect(lifecycle.acceptStart(generation: genB, shareId: "share-B"), "B Start succeeds after stopping still-local A")
        expect(lifecycle.activeShareId == "share-B", "B is now active")

        // 2. Delayed Stop for share A after B is installed locally leaves B intact.
        expect(!lifecycle.handleStop(shareId: "share-A"), "delayed Stop for A ignored while B active")
        expect(lifecycle.activeShareId == "share-B", "B remains active")

        // 3. Stop for new share B arriving BEFORE B's Start response is remembered and rejects B
        //    (both when no share is active locally and when A is still active locally).
        var earlyStopWhenIdle = HouseLocationLifecycle()
        let genEarlyIdle = earlyStopWhenIdle.beginRequest()
        expect(!earlyStopWhenIdle.handleStop(shareId: "share-early-1"), "no active tracking to stop when idle")
        expect(!earlyStopWhenIdle.acceptStart(generation: genEarlyIdle, shareId: "share-early-1"), "early Stop for B rejects B Start response")
        expect(earlyStopWhenIdle.activeShareId == nil, "stopped B does not start tracking")

        var earlyStopWhileAActive = HouseLocationLifecycle()
        let genA2 = earlyStopWhileAActive.beginRequest()
        expect(earlyStopWhileAActive.acceptStart(generation: genA2, shareId: "share-A2"), "A2 starts cleanly")
        let genB2 = earlyStopWhileAActive.beginRequest()
        expect(!earlyStopWhileAActive.handleStop(shareId: "share-B2"), "early Stop for B2 does not stop A2")
        expect(earlyStopWhileAActive.activeShareId == "share-A2", "A2 stays active")
        expect(!earlyStopWhileAActive.acceptStart(generation: genB2, shareId: "share-B2"), "early Stop for B2 rejects B2 Start response")
        expect(earlyStopWhileAActive.activeShareId == "share-A2", "B2 never overwrites A2")

        // 4. Unconditional invalidation (sign-out, pause, revoke) during in-flight Start cancels it.
        var signOutLifecycle = HouseLocationLifecycle()
        let genC = signOutLifecycle.beginRequest()
        signOutLifecycle.stopUnconditionally()
        expect(!signOutLifecycle.acceptStart(generation: genC, shareId: "share-C"), "sign-out cancels in-flight Start")
        expect(signOutLifecycle.activeShareId == nil, "no active share after sign-out")

        // 5. Unscoped Stop (nil or empty shareId) during in-flight Start cancels it.
        var unscopedLifecycle = HouseLocationLifecycle()
        let genD = unscopedLifecycle.beginRequest()
        _ = unscopedLifecycle.handleStop(shareId: nil)
        expect(!unscopedLifecycle.acceptStart(generation: genD, shareId: "share-D"), "unscoped Stop cancels in-flight Start")

        // 6. Pending-stop clearing policy.
        expect(HouseLocationPolicy.shouldClearPendingStop(ok: true, statusCode: 200), "200 clears pending stop")
        expect(HouseLocationPolicy.shouldClearPendingStop(ok: false, statusCode: 409), "409 clears pending stop")
        expect(HouseLocationPolicy.shouldClearPendingStop(ok: false, statusCode: 404), "404 clears pending stop")
        expect(!HouseLocationPolicy.shouldClearPendingStop(ok: false, statusCode: 0), "offline keeps pending stop")

        print("HouseLocationPolicyTests: all assertions passed")
    }
}
