import CoreLocation
import Foundation

/// Native CLLocationManager controller for owner-initiated one-off and live
/// location sharing on iOS. Background location updates are enabled strictly
/// while an active live share exists and turned off immediately on Stop,
/// expiry, server refusal (409/401/403/423), pause, revoke, or sign-out.
final class HouseLocationManager: NSObject, CLLocationManagerDelegate {
    private enum PendingAction {
        case once(generation: Int, completion: (Result<[String: Any], Error>) -> Void)
        case live(generation: Int, duration: String, completion: (Result<[String: Any], Error>) -> Void)
    }

    private let client: CompanionSocketClient
    private let manager = CLLocationManager()
    private let isoFormatter: ISO8601DateFormatter = {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fmt
    }()

    private var pendingAuth: PendingAction?
    private var pendingOnce: (generation: Int, completion: (Result<[String: Any], Error>) -> Void)?
    private var lifecycle = HouseLocationLifecycle()
    private var activeExpiresAt: Date?
    private var lastUploadAt: Date?
    private var expiryTimer: Timer?

    init(client: CompanionSocketClient) {
        self.client = client
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        manager.distanceFilter = HouseLocationPolicy.distanceFilterMeters
    }

    deinit {
        stopTrackingOnly()
    }

    func shareOnce(completion: @escaping (Result<[String: Any], Error>) -> Void) {
        DispatchQueue.main.async {
            let gen = self.lifecycle.beginRequest()
            guard self.hasLocationAuthorization() else {
                self.replacePendingAuth(.once(generation: gen, completion: completion), requestAlways: false)
                return
            }
            self.requestSingleFix(generation: gen, completion: completion)
        }
    }

    func startLive(duration: String, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        DispatchQueue.main.async {
            guard HouseLocationPolicy.isValidDuration(duration) else {
                completion(.failure(Self.makeError("Invalid live location duration")))
                return
            }
            let gen = self.lifecycle.beginRequest()
            guard self.hasLocationAuthorization() else {
                self.replacePendingAuth(.live(generation: gen, duration: duration, completion: completion), requestAlways: true)
                return
            }
            self.beginLiveShare(generation: gen, duration: duration, completion: completion)
        }
    }

    func stop(shareId: String?, completion: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            if self.lifecycle.handleStop(shareId: shareId) {
                self.stopHardwareAndTimerOnly()
            }
            if let shareId = shareId, !shareId.isEmpty {
                self.client.stopLocation(shareId: shareId) { [weak self] result in
                    let cleared = HouseLocationPolicy.shouldClearPendingStop(ok: result.ok, statusCode: result.statusCode)
                    if cleared {
                        self?.client.clearPendingStop(shareId)
                    } else {
                        self?.client.recordPendingStop(shareId)
                    }
                    DispatchQueue.main.async { completion(cleared) }
                }
            } else {
                completion(true)
            }
        }
    }

    func stopFromRemote(shareId: String?) {
        DispatchQueue.main.async {
            if self.lifecycle.handleStop(shareId: shareId) {
                self.stopHardwareAndTimerOnly()
            }
        }
    }

    func stopUnconditionally() {
        DispatchQueue.main.async {
            self.lifecycle.stopUnconditionally()
            self.failPendingAuth("Location sharing stopped")
            if let once = self.pendingOnce {
                self.pendingOnce = nil
                once.completion(.failure(Self.makeError("Location sharing stopped")))
            }
            self.stopHardwareAndTimerOnly()
        }
    }

    private func hasLocationAuthorization() -> Bool {
        let status = manager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    private func replacePendingAuth(_ action: PendingAction, requestAlways: Bool) {
        failPendingAuth("Superseded by another location request")
        let status = manager.authorizationStatus
        if status == .denied || status == .restricted {
            let err = Self.makeError("Location permission is required to share your location.")
            switch action {
            case .once(_, let completion): completion(.failure(err))
            case .live(_, _, let completion): completion(.failure(err))
            }
            return
        }
        pendingAuth = action
        if requestAlways {
            manager.requestAlwaysAuthorization()
        } else {
            manager.requestWhenInUseAuthorization()
        }
    }

    private func failPendingAuth(_ message: String) {
        guard let prev = pendingAuth else { return }
        pendingAuth = nil
        let err = Self.makeError(message)
        switch prev {
        case .once(_, let completion): completion(.failure(err))
        case .live(_, _, let completion): completion(.failure(err))
        }
    }

    private func requestSingleFix(generation: Int, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        if let prev = pendingOnce {
            pendingOnce = nil
            prev.completion(.failure(Self.makeError("Superseded by another location request")))
        }
        pendingOnce = (generation: generation, completion: completion)
        manager.requestLocation()
    }

    private func beginLiveShare(generation: Int, duration: String, completion: @escaping (Result<[String: Any], Error>) -> Void) {
        // Never publish a cached fix before tracking is active and generation is confirmed.
        client.startLiveLocation(
            duration: duration,
            latitude: nil,
            longitude: nil,
            accuracyMeters: nil,
            capturedAtIso: nil
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard result.ok, !result.shareId.isEmpty else {
                    completion(.failure(Self.makeError(Self.friendlyError(result.code))))
                    return
                }
                guard self.lifecycle.acceptStart(generation: generation, shareId: result.shareId) else {
                    self.cleanupOrphanedServerShare(result.shareId)
                    completion(.failure(Self.makeError("Location sharing was stopped.")))
                    return
                }
                let expiresAt = PhotoRequestPrompt.parseDeadline(result.expiresAtIso)
                self.startTracking(shareId: result.shareId, expiresAt: expiresAt)
                var payload: [String: Any] = ["active": true, "shareId": result.shareId]
                if !result.expiresAtIso.isEmpty {
                    payload["expiresAt"] = result.expiresAtIso
                }
                completion(.success(payload))
            }
        }
    }

    private func cleanupOrphanedServerShare(_ shareId: String) {
        guard !shareId.isEmpty else { return }
        client.stopLocation(shareId: shareId) { [weak self] res in
            if !HouseLocationPolicy.shouldClearPendingStop(ok: res.ok, statusCode: res.statusCode) {
                self?.client.recordPendingStop(shareId)
            }
        }
    }

    private func startTracking(shareId: String, expiresAt: Date?) {
        stopHardwareAndTimerOnly()
        activeExpiresAt = expiresAt
        lastUploadAt = nil

        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.startUpdatingLocation()

        if let expiresAt = expiresAt {
            let interval = max(0, expiresAt.timeIntervalSinceNow)
            expiryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
                guard let self = self, self.lifecycle.activeShareId == shareId else { return }
                self.stopTrackingOnly()
            }
        }
    }

    private func stopTrackingOnly() {
        lifecycle.clearActiveTracking()
        stopHardwareAndTimerOnly()
    }

    private func stopHardwareAndTimerOnly() {
        expiryTimer?.invalidate()
        expiryTimer = nil
        activeExpiresAt = nil
        lastUploadAt = nil
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        manager.showsBackgroundLocationIndicator = false
        manager.pausesLocationUpdatesAutomatically = true
    }

    private func recentLocation() -> CLLocation? {
        guard let loc = manager.location,
              loc.horizontalAccuracy >= 0,
              Date().timeIntervalSince(loc.timestamp) <= 120 else {
            return nil
        }
        return loc
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async {
            guard let action = self.pendingAuth else { return }
            let status = manager.authorizationStatus
            guard status != .notDetermined else { return }
            self.pendingAuth = nil
            guard status == .authorizedWhenInUse || status == .authorizedAlways else {
                let err = Self.makeError("Location permission is required to share your location.")
                switch action {
                case .once(_, let completion): completion(.failure(err))
                case .live(_, _, let completion): completion(.failure(err))
                }
                return
            }
            switch action {
            case .once(let gen, let completion):
                guard HouseLocationPolicy.shouldAcceptStartCompletion(startedGeneration: gen, currentGeneration: self.lifecycle.generation) else {
                    completion(.failure(Self.makeError("Location sharing was stopped.")))
                    return
                }
                self.requestSingleFix(generation: gen, completion: completion)
            case .live(let gen, let duration, let completion):
                guard HouseLocationPolicy.shouldAcceptStartCompletion(startedGeneration: gen, currentGeneration: self.lifecycle.generation) else {
                    completion(.failure(Self.makeError("Location sharing was stopped.")))
                    return
                }
                self.beginLiveShare(generation: gen, duration: duration, completion: completion)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        let iso = isoFormatter.string(from: loc.timestamp)
        let acc = loc.horizontalAccuracy

        if let once = pendingOnce {
            pendingOnce = nil
            guard HouseLocationPolicy.shouldAcceptStartCompletion(
                startedGeneration: once.generation,
                currentGeneration: lifecycle.generation
            ) else {
                once.completion(.failure(Self.makeError("Location sharing was stopped.")))
                return
            }
            client.shareLocationOnce(
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                accuracyMeters: acc,
                capturedAtIso: iso
            ) { result in
                DispatchQueue.main.async {
                    guard result.ok, !result.shareId.isEmpty else {
                        once.completion(.failure(Self.makeError(Self.friendlyError(result.code))))
                        return
                    }
                    var payload: [String: Any] = ["active": true, "shareId": result.shareId]
                    if !result.expiresAtIso.isEmpty {
                        payload["expiresAt"] = result.expiresAtIso
                    }
                    once.completion(.success(payload))
                }
            }
        }

        guard let shareId = lifecycle.activeShareId, !shareId.isEmpty else { return }
        let now = Date()
        if let expiresAt = activeExpiresAt, now >= expiresAt {
            stopTrackingOnly()
            return
        }
        if let last = lastUploadAt, now.timeIntervalSince(last) < HouseLocationPolicy.minUploadIntervalSeconds {
            return
        }
        lastUploadAt = now

        client.updateLiveLocation(
            shareId: shareId,
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            accuracyMeters: acc,
            capturedAtIso: iso
        ) { [weak self] result in
            if HouseLocationPolicy.shouldHalt(statusCode: result.statusCode) {
                DispatchQueue.main.async {
                    guard let self = self, self.lifecycle.activeShareId == shareId else { return }
                    self.stopTrackingOnly()
                }
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let once = pendingOnce {
            pendingOnce = nil
            once.completion(.failure(Self.makeError("Could not get a current GPS fix — check that Location Services are on.")))
        }
    }

    private static func friendlyError(_ code: String) -> String {
        switch code {
        case "no_residents_allowed":
            return "Allow at least one resident to see location first."
        case "device_unavailable", "paused":
            return "This phone is paused or unavailable."
        case "capability_unavailable":
            return "Location capability is not enabled for this phone yet."
        case "network_error":
            return "Could not reach the server to update location."
        default:
            return "Could not update location sharing."
        }
    }

    private static func makeError(_ message: String) -> NSError {
        NSError(domain: "HouseLocationManager", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
