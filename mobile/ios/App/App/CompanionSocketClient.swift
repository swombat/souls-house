import Foundation

struct PhotoRequestPrompt {
    let requestId: String
    let residentName: String
    let chatTitle: String
    let reason: String
    let deadline: Date?

    func isExpired(at now: Date = Date()) -> Bool {
        guard let deadline = deadline else { return false }
        return now >= deadline
    }

    static func parseDeadline(_ iso: String?) -> Date? {
        guard let iso = iso, !iso.isEmpty else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = withFractional.date(from: iso) { return parsed }
        return ISO8601DateFormatter().date(from: iso)
    }
}

protocol CompanionSocketClientDelegate: AnyObject {
    func companionClient(_ client: CompanionSocketClient, didChangeConnection connected: Bool)
    func companionClient(_ client: CompanionSocketClient, didReceivePhotoRequest prompt: PhotoRequestPrompt)
    func companionClient(_ client: CompanionSocketClient, didCancelPhotoRequest requestId: String)
    func companionClient(_ client: CompanionSocketClient, didStopLocation shareId: String)
    func companionClient(_ client: CompanionSocketClient, didReceiveDeviceControl reason: String)
}

protocol CompanionBindingStore: AnyObject {
    var deviceCredential: String? { get }
    var deviceId: String? { get }
    var serverOrigin: String? { get }
    var isEnrolled: Bool { get }
    var pendingStopShareId: String? { get }
    func getOrCreateInstallationSecret() -> String
    func saveDeviceBinding(deviceId: String, deviceCredential: String, serverOrigin: String)
    func updateDeviceCredential(_ credential: String)
    func clearDeviceBinding()
    func setPendingStopShareId(_ shareId: String)
    func clearPendingStopShareId(_ shareId: String?)
}

protocol CompanionWebSocketTask: AnyObject {
    func cancelSocket(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: CompanionWebSocketTask {
    func cancelSocket(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        cancel(with: closeCode, reason: reason)
    }
}

struct LocationShareResult {
    let ok: Bool
    let statusCode: Int
    let code: String
    let shareId: String
    let expiresAtIso: String
}

/// Native HTTP + ActionCable CompanionChannel client for iOS.
final class CompanionSocketClient {
    private let store: CompanionBindingStore
    weak var delegate: CompanionSocketClientDelegate?
    private let session: URLSession
    private var wsTask: CompanionWebSocketTask?
    private let queue = DispatchQueue(label: "house.souls.app.companion-socket")
    private static let reconnectBackoffSeconds: [TimeInterval] = [2, 4, 8, 15, 30]
    private var reconnectWorkItem: DispatchWorkItem?
    private var reconnectAttempt = 0
    private var wantConnected = false
    private var connecting = false
    private var connectGeneration = 0
    private(set) var isConnected = false

    init(store: CompanionBindingStore) {
        self.store = store
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    func redeemEnrollment(serverOrigin: String, enrollmentToken: String, deviceRequestId: String,
                          completion: @escaping (Result<String, Error>) -> Void) {
        guard let url = URL(string: "\(serverOrigin)/api/v1/companion/phone/enroll") else {
            completion(.failure(URLError(.badURL)))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: String] = [
            "enrollment_token": enrollmentToken,
            "installation_secret": store.getOrCreateInstallationSecret(),
            "device_request_id": deviceRequestId,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        session.dataTask(with: req) { [weak self] data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            guard let self = self,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let deviceId = json["device_id"] as? String,
                  let credential = json["device_credential"] as? String else {
                completion(.failure(URLError(.userAuthenticationRequired)))
                return
            }
            self.store.saveDeviceBinding(deviceId: deviceId, deviceCredential: credential, serverOrigin: serverOrigin)
            completion(.success(deviceId))
        }.resume()
    }

    func revokeOnSignOut(completion: @escaping () -> Void) {
        disconnect()
        let credential = store.deviceCredential
        let origin = store.serverOrigin
        store.clearDeviceBinding()
        guard let credential = credential, let origin = origin,
              let url = URL(string: "\(origin)/api/v1/companion/revoke") else {
            completion()
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        session.dataTask(with: req) { _, _, _ in
            completion()
        }.resume()
    }

    func connect() {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard self.store.isEnrolled else { return }
            self.wantConnected = true
            self.cancelReconnectOnQueue()
            guard self.wsTask == nil, !self.connecting else { return }
            self.reconnectAttempt = 0
            self.connectGeneration += 1
            let generation = self.connectGeneration
            self.startConnectOnQueue(expectedGeneration: generation)
        }
    }

    private func startConnectOnQueue(expectedGeneration generation: Int) {
        guard self.wantConnected,
              self.connectGeneration == generation,
              self.wsTask == nil,
              !self.connecting,
              self.store.isEnrolled,
              let origin = self.store.serverOrigin,
              let credential = self.store.deviceCredential,
              let sessionUrl = URL(string: "\(origin)/api/v1/companion/session") else { return }

        self.connecting = true
            var req = URLRequest(url: sessionUrl)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
            let body: [String: Any] = [
                "request_id": UUID().uuidString,
                "capabilities": ["camera", "location"],
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)

            self.session.dataTask(with: req) { [weak self] data, response, _ in
                guard let self = self else { return }
                self.queue.async {
                    guard let http = response as? HTTPURLResponse else {
                        if self.connectGeneration == generation {
                            self.connecting = false
                            self.scheduleReconnectOnQueue()
                        }
                        return
                    }
                    if http.statusCode == 401 {
                        if self.connectGeneration == generation {
                            self.connecting = false
                            self.wantConnected = false
                            self.cancelReconnectOnQueue()
                            self.store.clearDeviceBinding()
                            self.delegate?.companionClient(self, didReceiveDeviceControl: "revoked")
                        }
                        return
                    }
                    if http.statusCode == 423 {
                        if self.connectGeneration == generation {
                            self.connecting = false
                            self.wantConnected = false
                            self.cancelReconnectOnQueue()
                            self.delegate?.companionClient(self, didReceiveDeviceControl: "paused")
                        }
                        return
                    }
                    if http.statusCode == 409 {
                        guard self.connectGeneration == generation else { return }
                        // Inside the 60s credential-rotation recovery window: request a fresh
                        // one-use ActionCable ticket using the current credential so foreground
                        // reconnects happen immediately instead of stalling for 60s.
                        self.fetchCableTicketOnQueue(origin: origin, credential: credential, generation: generation)
                        return
                    }
                    guard (200..<300).contains(http.statusCode),
                          let data = data,
                          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let rotated = json["device_credential"] as? String,
                          let ticket = json["cable_ticket"] as? String else {
                        if self.connectGeneration == generation {
                            self.connecting = false
                            self.scheduleReconnectOnQueue()
                        }
                        return
                    }

                    // Persist rotated credential immediately before opening WebSocket.
                    self.store.updateDeviceCredential(rotated)
                    guard self.connectGeneration == generation else { return }
                    self.connecting = false
                    guard self.wantConnected else { return }
                    self.flushPendingStop()
                    self.openWebSocketOnQueue(origin: origin, ticket: ticket)
                }
            }.resume()
    }

    private func fetchCableTicketOnQueue(origin: String, credential: String, generation: Int) {
        guard let ticketUrl = URL(string: "\(origin)/api/v1/companion/ticket") else {
            connecting = false
            scheduleReconnectOnQueue()
            return
        }
        var req = URLRequest(url: ticketUrl)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["capabilities": ["camera", "location"]])

        session.dataTask(with: req) { [weak self] data, response, _ in
            guard let self = self else { return }
            self.queue.async {
                guard self.connectGeneration == generation else { return }
                self.connecting = false
                guard let http = response as? HTTPURLResponse else {
                    self.scheduleReconnectOnQueue()
                    return
                }
                if http.statusCode == 401 {
                    self.wantConnected = false
                    self.cancelReconnectOnQueue()
                    self.store.clearDeviceBinding()
                    self.delegate?.companionClient(self, didReceiveDeviceControl: "revoked")
                    return
                }
                if http.statusCode == 423 {
                    self.wantConnected = false
                    self.cancelReconnectOnQueue()
                    self.delegate?.companionClient(self, didReceiveDeviceControl: "paused")
                    return
                }
                guard (200..<300).contains(http.statusCode),
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let ticket = json["cable_ticket"] as? String else {
                    self.scheduleReconnectOnQueue()
                    return
                }
                guard self.wantConnected else { return }
                self.flushPendingStop()
                self.openWebSocketOnQueue(origin: origin, ticket: ticket)
            }
        }.resume()
    }

    func disconnect() {
        queue.async { [weak self] in
            self?.disconnectOnQueue()
        }
    }

    private func disconnectOnQueue() {
        wantConnected = false
        connecting = false
        connectGeneration += 1
        cancelReconnectOnQueue()
        wsTask?.cancelSocket(with: .normalClosure, reason: nil)
        wsTask = nil
        if isConnected {
            isConnected = false
            delegate?.companionClient(self, didChangeConnection: false)
        }
    }

    /// Internal test helper to install a fake active socket without network I/O.
    func installSocketForTesting(_ task: CompanionWebSocketTask) {
        queue.sync {
            self.wantConnected = true
            self.connecting = false
            self.connectGeneration += 1
            self.cancelReconnectOnQueue()
            self.wsTask = task
            self.isConnected = false
        }
    }

    /// Internal test helper to wait for queued frame/disconnect operations to complete.
    func drainQueueForTesting() {
        queue.sync {}
    }
        }
    }

    private func cancelReconnectOnQueue() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
    }

    private func scheduleReconnectOnQueue() {
        guard wantConnected, store.isEnrolled else { return }
        cancelReconnectOnQueue()
        let scheduledGeneration = connectGeneration
        let idx = min(reconnectAttempt, Self.reconnectBackoffSeconds.count - 1)
        let delay = Self.reconnectBackoffSeconds[idx]
        reconnectAttempt = min(reconnectAttempt + 1, Self.reconnectBackoffSeconds.count)
        let item = DispatchWorkItem { [weak self] in
            guard let self = self,
                  self.wantConnected,
                  self.connectGeneration == scheduledGeneration,
                  self.store.isEnrolled else { return }
            self.startConnectOnQueue(expectedGeneration: scheduledGeneration)
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func openWebSocketOnQueue(origin: String, ticket: String) {
        guard self.wsTask == nil, self.wantConnected else { return }
        let wsOrigin = origin
            .replacingOccurrences(of: "https://", with: "wss://")
            .replacingOccurrences(of: "http://", with: "ws://")
        guard let url = URL(string: "\(wsOrigin)/cable") else { return }
        var req = URLRequest(url: url)
        req.setValue("actioncable-v1-json, souls-house.companion.\(ticket)", forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = self.session.webSocketTask(with: req)
        self.wsTask = task
        task.resume()

        let subscribe = #"{"command":"subscribe","identifier":"{\"channel\":\"CompanionChannel\"}"}"#
        task.send(.string(subscribe)) { _ in }
        self.receiveNext(task: task)
    }

    private func receiveNext(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    self.handleFrame(text, task: task)
                }
                self.receiveNext(task: task)
            case .failure:
                self.queue.async {
                    if self.wsTask === task {
                        self.wsTask = nil
                        if self.isConnected {
                            self.isConnected = false
                            self.delegate?.companionClient(self, didChangeConnection: false)
                        }
                        if self.wantConnected && self.store.isEnrolled {
                            self.scheduleReconnectOnQueue()
                        }
                    }
                }
            }
        }
    }

    func handleFrame(_ text: String, task: CompanionWebSocketTask) {
        guard let data = text.data(using: .utf8),
              let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let frameType = frame["type"] as? String {
            if frameType == "reject_subscription" {
                queue.async { [weak self] in
                    guard let self = self, self.wsTask === task else { return }
                    self.disconnectOnQueue()
                }
            }
            return
        }
        guard let message = frame["message"] as? [String: Any],
              let type = message["type"] as? String else { return }

        queue.async { [weak self] in
            guard let self = self, self.wsTask === task else { return }
            switch type {
            case "ready":
                guard self.wantConnected else { return }
                self.reconnectAttempt = 0
                self.isConnected = true
                self.delegate?.companionClient(self, didChangeConnection: true)
            case "phone_photo_request":
                if let requestId = message["request_id"] as? String, !requestId.isEmpty {
                    let prompt = PhotoRequestPrompt(
                        requestId: requestId,
                        residentName: (message["resident_name"] as? String) ?? "A resident",
                        chatTitle: (message["chat_title"] as? String) ?? "this conversation",
                        reason: (message["reason"] as? String) ?? "",
                        deadline: PhotoRequestPrompt.parseDeadline(message["deadline"] as? String)
                    )
                    self.delegate?.companionClient(self, didReceivePhotoRequest: prompt)
                }
            case "phone_request_cancelled":
                self.delegate?.companionClient(self, didCancelPhotoRequest: (message["request_id"] as? String) ?? "")
            case "phone_location_stopped":
                self.delegate?.companionClient(self, didStopLocation: (message["share_id"] as? String) ?? "")
            case "pause":
                self.delegate?.companionClient(self, didReceiveDeviceControl: type)
            case "revoke":
                self.store.clearDeviceBinding()
                self.disconnectOnQueue()
                self.delegate?.companionClient(self, didReceiveDeviceControl: type)
            default:
                break
            }
        }
    }

    func ackPhotoRequest(_ requestId: String) {
        postEmpty(path: "/api/v1/companion/phone/photo_requests/\(requestId)/ack")
    }

    func declinePhotoRequest(_ requestId: String) {
        postEmpty(path: "/api/v1/companion/phone/photo_requests/\(requestId)/decline")
    }

    func uploadPhoto(requestId: String, jpegData: Data, completion: @escaping (Bool) -> Void) {
        guard let origin = store.serverOrigin,
              let credential = store.deviceCredential,
              let url = URL(string: "\(origin)/api/v1/companion/phone/photo_requests/\(requestId)/photo") else {
            completion(false)
            return
        }
        let boundary = "Boundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"photo.jpg\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpegData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        session.dataTask(with: req) { _, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            completion(ok)
        }.resume()
    }

    func shareLocationOnce(latitude: Double, longitude: Double, accuracyMeters: Double?, capturedAtIso: String?,
                           completion: @escaping (LocationShareResult) -> Void) {
        var payload: [String: Any] = ["mode": "once", "latitude": latitude, "longitude": longitude]
        if let acc = accuracyMeters { payload["accuracy_meters"] = acc }
        if let ts = capturedAtIso, !ts.isEmpty { payload["captured_at"] = ts }
        executeLocationRequest(method: "POST", payload: payload, completion: completion)
    }

    func startLiveLocation(duration: String, latitude: Double?, longitude: Double?, accuracyMeters: Double?,
                           capturedAtIso: String?, completion: @escaping (LocationShareResult) -> Void) {
        var payload: [String: Any] = ["mode": "live", "share_action": "start", "duration": duration]
        if let lat = latitude, let lng = longitude {
            payload["latitude"] = lat
            payload["longitude"] = lng
            if let acc = accuracyMeters { payload["accuracy_meters"] = acc }
            if let ts = capturedAtIso, !ts.isEmpty { payload["captured_at"] = ts }
        }
        executeLocationRequest(method: "POST", payload: payload, completion: completion)
    }

    func updateLiveLocation(shareId: String, latitude: Double, longitude: Double, accuracyMeters: Double?,
                            capturedAtIso: String?, completion: @escaping (LocationShareResult) -> Void) {
        var payload: [String: Any] = [
            "mode": "live",
            "share_id": shareId,
            "latitude": latitude,
            "longitude": longitude,
        ]
        if let acc = accuracyMeters { payload["accuracy_meters"] = acc }
        if let ts = capturedAtIso, !ts.isEmpty { payload["captured_at"] = ts }
        executeLocationRequest(method: "POST", payload: payload, completion: completion)
    }

    func stopLocation(shareId: String, completion: @escaping (LocationShareResult) -> Void) {
        executeLocationRequest(method: "DELETE", payload: ["share_id": shareId], completion: completion)
    }

    func recordPendingStop(_ shareId: String) {
        store.setPendingStopShareId(shareId)
    }

    func clearPendingStop(_ shareId: String?) {
        store.clearPendingStopShareId(shareId)
    }

    func flushPendingStop() {
        guard let pending = store.pendingStopShareId, !pending.isEmpty else { return }
        stopLocation(shareId: pending) { [weak self] result in
            if HouseLocationPolicy.shouldClearPendingStop(ok: result.ok, statusCode: result.statusCode) {
                self?.store.clearPendingStopShareId(pending)
            }
        }
    }

    private func executeLocationRequest(method: String, payload: [String: Any],
                                        completion: @escaping (LocationShareResult) -> Void) {
        guard let origin = store.serverOrigin,
              let credential = store.deviceCredential,
              let url = URL(string: "\(origin)/api/v1/companion/phone/location") else {
            completion(LocationShareResult(ok: false, statusCode: 401, code: "unauthorized", shareId: "", expiresAtIso: ""))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        session.dataTask(with: req) { data, response, error in
            if error != nil {
                completion(LocationShareResult(ok: false, statusCode: 0, code: "network_error", shareId: "", expiresAtIso: ""))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ok = (200..<300).contains(status)
            var code = ""
            var shareId = ""
            var expiresAt = ""
            if let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                code = (json["code"] as? String) ?? (json["error"] as? String) ?? ""
                shareId = (json["share_id"] as? String) ?? ""
                expiresAt = (json["expires_at"] as? String) ?? ""
            }
            completion(LocationShareResult(ok: ok, statusCode: status, code: code, shareId: shareId, expiresAtIso: expiresAt))
        }.resume()
    }

    private func postEmpty(path: String) {
        guard let origin = store.serverOrigin,
              let credential = store.deviceCredential,
              let url = URL(string: "\(origin)\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
        session.dataTask(with: req) { _, _, _ in }.resume()
    }
}
