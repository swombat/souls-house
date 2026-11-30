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
/// exercise the exact share-scoped Stop vs in-flight Start and unconditional invalidation logic:
/// - `generation` advances ONLY on unconditional invalidation (sign-out, pause, revoke, unscoped Stop).
/// - Share-scoped Stops never advance `generation`, so stopping still-local A never cancels in-flight B.
/// - Share-scoped Stops are remembered in `stoppedShareIds` so a Stop for B that arrives before B's
///   Start HTTP response still rejects B when the response lands.
struct HouseLocationLifecycle {
    private static let maxRememberedStops = 64

    private(set) var generation: Int = 0
    private(set) var activeShareId: String? = nil
    private var stoppedShareIds: [String] = []

    func beginRequest() -> Int {
        generation
    }

    func canAcceptStart(generation startedGeneration: Int, shareId: String) -> Bool {
        guard !shareId.isEmpty,
              HouseLocationPolicy.shouldAcceptStartCompletion(
                  startedGeneration: startedGeneration,
                  currentGeneration: generation
              ) else {
            return false
        }
        return !stoppedShareIds.contains(shareId)
    }

    mutating func acceptStart(generation startedGeneration: Int, shareId: String) -> Bool {
        guard canAcceptStart(generation: startedGeneration, shareId: shareId) else { return false }
        activeShareId = shareId
        return true
    }

    @discardableResult
    mutating func handleStop(shareId: String?) -> Bool {
        let shouldStop = HouseLocationPolicy.shouldStop(
            activeShareId: activeShareId,
            eventShareId: shareId
        )
        if let id = shareId, !id.isEmpty {
            rememberStopped(id)
        } else {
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

    private mutating func rememberStopped(_ shareId: String) {
        if !stoppedShareIds.contains(shareId) {
            stoppedShareIds.append(shareId)
            if stoppedShareIds.count > Self.maxRememberedStops {
                stoppedShareIds.removeFirst(stoppedShareIds.count - Self.maxRememberedStops)
            }
        }
    }
}
