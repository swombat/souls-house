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
        // 1. Delayed Stop for share A during in-flight Start for share B must NOT cancel B.
        var lifecycle = HouseLocationLifecycle()
        let genA = lifecycle.beginRequest()
        expect(lifecycle.acceptStart(generation: genA, shareId: "share-A"), "A starts cleanly")
        expect(lifecycle.handleStop(shareId: "share-A"), "local Stop for A stops tracking")
        expect(lifecycle.activeShareId == nil, "activeShareId cleared after stopping A")

        // User starts B; Start HTTP request is in flight (activeShareId is still nil).
        let genB = lifecycle.beginRequest()
        // Delayed remote phone_location_stopped for A arrives while B Start is in flight.
        expect(!lifecycle.handleStop(shareId: "share-A"), "delayed Stop for A does not stop tracking")
        expect(lifecycle.generation == genB, "delayed Stop for A does not advance generation")
        // B's Start response arrives and must be accepted, not deleted as an orphan.
        expect(lifecycle.acceptStart(generation: genB, shareId: "share-B"), "B Start succeeds after delayed A Stop")
        expect(lifecycle.activeShareId == "share-B", "B is now active")

        // 2. Delayed Stop for share A after B is installed locally also leaves B intact.
        expect(!lifecycle.handleStop(shareId: "share-A"), "delayed Stop for A ignored while B active")
        expect(lifecycle.activeShareId == "share-B", "B remains active")

        // 3. Unconditional invalidation (sign-out, pause, revoke) during in-flight Start cancels it.
        var signOutLifecycle = HouseLocationLifecycle()
        let genC = signOutLifecycle.beginRequest()
        signOutLifecycle.stopUnconditionally()
        expect(!signOutLifecycle.acceptStart(generation: genC, shareId: "share-C"), "sign-out cancels in-flight Start")
        expect(signOutLifecycle.activeShareId == nil, "no active share after sign-out")

        // 4. Unscoped Stop (nil or empty shareId) during in-flight Start cancels it.
        var unscopedLifecycle = HouseLocationLifecycle()
        let genD = unscopedLifecycle.beginRequest()
        _ = unscopedLifecycle.handleStop(shareId: nil)
        expect(!unscopedLifecycle.acceptStart(generation: genD, shareId: "share-D"), "unscoped Stop cancels in-flight Start")

        // 5. Pending-stop clearing policy.
        expect(HouseLocationPolicy.shouldClearPendingStop(ok: true, statusCode: 200), "200 clears pending stop")
        expect(HouseLocationPolicy.shouldClearPendingStop(ok: false, statusCode: 409), "409 clears pending stop")
        expect(HouseLocationPolicy.shouldClearPendingStop(ok: false, statusCode: 404), "404 clears pending stop")
        expect(!HouseLocationPolicy.shouldClearPendingStop(ok: false, statusCode: 0), "offline keeps pending stop")

        print("HouseLocationPolicyTests: all assertions passed")
    }
}
