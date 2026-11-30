import CoreLocation
import Foundation

enum HouseLocationPolicy {
    static let minUploadIntervalSeconds: TimeInterval = 30
    static let distanceFilterMeters: CLLocationDistance = kCLDistanceFilterNone

    static func isValidDuration(_ duration: String) -> Bool {
        duration == "1h" || duration == "4h" || duration == "until_stopped"
    }

    static func shouldAcceptStartCompletion(startedGeneration: Int, currentGeneration: Int) -> Bool {
        startedGeneration == currentGeneration
    }

    /// Returns true when a stop signal should advance lifecycleGeneration (invalidating
    /// any in-flight permission prompt or Start HTTP completion).
    /// - Empty/nil eventShareId is an unconditional stop (sign-out, pause, revoke, unscoped stop)
    ///   and always invalidates in-flight Starts.
    /// - Non-empty eventShareId invalidates ONLY when it matches activeShareId, so a delayed
    ///   Stop for share A cannot cancel an in-flight Start for share B.
    static func shouldInvalidateLifecycle(activeShareId: String?, eventShareId: String?) -> Bool {
        guard let event = eventShareId, !event.isEmpty else { return true }
        return activeShareId == event
    }

    static func shouldClearPendingStop(ok: Bool, statusCode: Int) -> Bool {
        ok || statusCode == 404 || statusCode == 409
    }

    static func shouldStop(activeShareId: String?, eventShareId: String?) -> Bool {
        guard let active = activeShareId, !active.isEmpty else { return false }
        guard let event = eventShareId, !event.isEmpty else { return true }
        return active == event
    }

    static func shouldHalt(statusCode: Int) -> Bool {
        statusCode == 401 || statusCode == 403 || statusCode == 409 || statusCode == 423
    }
}

/// Stateful lifecycle tracker used directly by HouseLocationManager so unit tests
/// exercise the exact share-scoped Stop vs in-flight Start and unconditional invalidation logic.
struct HouseLocationLifecycle {
    private(set) var generation: Int = 0
    private(set) var activeShareId: String? = nil

    func beginRequest() -> Int {
        generation
    }

    mutating func acceptStart(generation startedGeneration: Int, shareId: String) -> Bool {
        guard !shareId.isEmpty,
              HouseLocationPolicy.shouldAcceptStartCompletion(
                  startedGeneration: startedGeneration,
                  currentGeneration: generation
              ) else {
            return false
        }
        activeShareId = shareId
        return true
    }

    @discardableResult
    mutating func handleStop(shareId: String?) -> Bool {
        let shouldInvalidate = HouseLocationPolicy.shouldInvalidateLifecycle(
            activeShareId: activeShareId,
            eventShareId: shareId
        )
        let shouldStop = HouseLocationPolicy.shouldStop(
            activeShareId: activeShareId,
            eventShareId: shareId
        )
        if shouldInvalidate {
            generation += 1
        }
        if shouldStop {
            activeShareId = nil
        }
        return shouldStop
    }

    mutating func stopUnconditionally() {
        generation += 1
        activeShareId = nil
    }

    mutating func clearActiveTracking() {
        activeShareId = nil
    }
}
