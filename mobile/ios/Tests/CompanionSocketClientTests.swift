import Foundation

private var failures = 0

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    if actual != expected {
        fputs("FAIL: \(message): expected \(expected), got \(actual)\n", stderr)
        failures += 1
    }
}

private final class FakeBindingStore: CompanionBindingStore {
    var deviceId: String? = "dev-current"
    var deviceCredential: String? = "shcd_current_credential"
    var serverOrigin: String? = "https://souls.house"
    var pendingStopShareId: String? = nil
    var clearCount = 0

    var isEnrolled: Bool {
        guard let cred = deviceCredential else { return false }
        return !cred.isEmpty
    }

    func getOrCreateInstallationSecret() -> String { "shpi_test" }
    func saveDeviceBinding(deviceId: String, deviceCredential: String, serverOrigin: String) {
        self.deviceId = deviceId
        self.deviceCredential = deviceCredential
        self.serverOrigin = serverOrigin
    }
    func updateDeviceCredential(_ credential: String) {
        self.deviceCredential = credential
    }
    func clearDeviceBinding() {
        clearCount += 1
        deviceId = nil
        deviceCredential = nil
        pendingStopShareId = nil
    }
    func setPendingStopShareId(_ shareId: String) {
        pendingStopShareId = shareId
    }
    func clearPendingStopShareId(_ shareId: String?) {
        if let current = pendingStopShareId,
           shareId == nil || shareId!.isEmpty || current == shareId {
            pendingStopShareId = nil
        }
    }
}

private final class FakeWebSocketTask: CompanionWebSocketTask {
    var cancelCount = 0
    func cancelSocket(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        cancelCount += 1
    }
}

private final class RecordingDelegate: CompanionSocketClientDelegate {
    var connectionStates: [Bool] = []
    var photoRequests: [String] = []
    var cancelledRequests: [String] = []
    var stoppedLocations: [String] = []
    var deviceControls: [String] = []

    func companionClient(_ client: CompanionSocketClient, didChangeConnection connected: Bool) {
        connectionStates.append(connected)
    }
    func companionClient(_ client: CompanionSocketClient, didReceivePhotoRequest prompt: PhotoRequestPrompt) {
        photoRequests.append(prompt.requestId)
    }
    func companionClient(_ client: CompanionSocketClient, didCancelPhotoRequest requestId: String) {
        cancelledRequests.append(requestId)
    }
    func companionClient(_ client: CompanionSocketClient, didStopLocation shareId: String) {
        stoppedLocations.append(shareId)
    }
    func companionClient(_ client: CompanionSocketClient, didReceiveDeviceControl reason: String) {
        deviceControls.append(reason)
    }
}

@main
struct CompanionSocketClientTests {
    static func main() {
        // Test 1: Stale frames from replaced connection cannot affect current connection; current frames apply.
        do {
            let store = FakeBindingStore()
            let delegate = RecordingDelegate()
            let client = CompanionSocketClient(store: store)
            client.delegate = delegate

            let oldSocket = FakeWebSocketTask()
            let currentSocket = FakeWebSocketTask()

            client.installSocketForTesting(oldSocket)
            client.handleFrame(#"{"message":{"type":"ready"}}"#, task: oldSocket)
            client.drainQueueForTesting()
            expectEqual(client.isConnected, true, "oldSocket reaches ready")

            client.installSocketForTesting(currentSocket)
            client.handleFrame(#"{"message":{"type":"ready"}}"#, task: currentSocket)
            client.drainQueueForTesting()
            expectEqual(client.isConnected, true, "currentSocket reaches ready")

            client.handleFrame(#"{"type":"reject_subscription"}"#, task: oldSocket)
            client.handleFrame(#"{"message":{"type":"revoke"}}"#, task: oldSocket)
            client.handleFrame(#"{"message":{"type":"pause"}}"#, task: oldSocket)
            client.handleFrame(#"{"message":{"type":"phone_photo_request","request_id":"stale-req"}}"#, task: oldSocket)
            client.handleFrame(#"{"message":{"type":"phone_request_cancelled","request_id":"stale-cancel"}}"#, task: oldSocket)
            client.handleFrame(#"{"message":{"type":"phone_location_stopped","share_id":"stale-share"}}"#, task: oldSocket)
            client.drainQueueForTesting()

            expectEqual(store.isEnrolled, true, "stale revoke must not clear current binding")
            expectEqual(store.clearCount, 0, "stale revoke must not call clearDeviceBinding")
            expectEqual(client.isConnected, true, "stale frames must not disconnect current socket")
            expectEqual(currentSocket.cancelCount, 0, "stale frames must not cancel current socket")
            expectEqual(delegate.photoRequests, [], "stale photo request ignored")
            expectEqual(delegate.cancelledRequests, [], "stale cancel ignored")
            expectEqual(delegate.stoppedLocations, [], "stale location stop ignored")
            expectEqual(delegate.deviceControls, [], "stale control ignored")

            client.handleFrame(#"{"message":{"type":"phone_photo_request","request_id":"live-req"}}"#, task: currentSocket)
            client.handleFrame(#"{"message":{"type":"phone_request_cancelled","request_id":"live-cancel"}}"#, task: currentSocket)
            client.handleFrame(#"{"message":{"type":"phone_location_stopped","share_id":"live-share"}}"#, task: currentSocket)
            client.handleFrame(#"{"message":{"type":"pause"}}"#, task: currentSocket)
            client.drainQueueForTesting()

            expectEqual(delegate.photoRequests, ["live-req"], "current photo request applies")
            expectEqual(delegate.cancelledRequests, ["live-cancel"], "current cancel applies")
            expectEqual(delegate.stoppedLocations, ["live-share"], "current location stop applies")
            expectEqual(delegate.deviceControls, ["pause"], "current pause applies")
            expectEqual(store.isEnrolled, true, "pause does not clear binding")

            client.handleFrame(#"{"message":{"type":"revoke"}}"#, task: currentSocket)
            client.drainQueueForTesting()
            expectEqual(store.isEnrolled, false, "current revoke clears binding")
            expectEqual(store.clearCount, 1, "current revoke calls clearDeviceBinding once")
            expectEqual(client.isConnected, false, "current revoke marks disconnected")
            expectEqual(currentSocket.cancelCount, 1, "current revoke cancels current socket")
            expectEqual(delegate.deviceControls, ["pause", "revoke"], "current revoke notifies delegate")
        }

        // Test 2: reject_subscription acts on current socket in the same queue turn and ignores stale socket.
        do {
            let store = FakeBindingStore()
            let delegate = RecordingDelegate()
            let client = CompanionSocketClient(store: store)
            client.delegate = delegate

            let oldSocket = FakeWebSocketTask()
            let currentSocket = FakeWebSocketTask()

            client.installSocketForTesting(oldSocket)
            client.installSocketForTesting(currentSocket)
            client.handleFrame(#"{"message":{"type":"ready"}}"#, task: currentSocket)
            client.drainQueueForTesting()
            expectEqual(client.isConnected, true, "currentSocket ready before reject test")

            client.handleFrame(#"{"type":"reject_subscription"}"#, task: oldSocket)
            client.drainQueueForTesting()
            expectEqual(client.isConnected, true, "stale reject_subscription ignored")
            expectEqual(currentSocket.cancelCount, 0, "stale reject_subscription does not cancel current socket")

            client.handleFrame(#"{"type":"reject_subscription"}"#, task: currentSocket)
            client.drainQueueForTesting()
            expectEqual(client.isConnected, false, "current reject_subscription disconnects")
            expectEqual(currentSocket.cancelCount, 1, "current reject_subscription cancels current socket")
        }

        if failures > 0 {
            fputs("CompanionSocketClientTests: \(failures) failure(s)\n", stderr)
            exit(1)
        }
        print("CompanionSocketClientTests: all assertions passed")
    }
}
