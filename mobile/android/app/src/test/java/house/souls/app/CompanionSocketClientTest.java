package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import java.util.ArrayList;
import java.util.List;
import okhttp3.Request;
import okhttp3.WebSocket;
import okio.ByteString;
import org.junit.Test;

public class CompanionSocketClientTest {
    private static final class FakeBindingStore implements CompanionSocketClient.BindingStore {
        String deviceId = "dev-current";
        String credential = "shcd_current_credential";
        String origin = "https://souls.house";
        String pendingStopShareId = null;
        int clearCount = 0;

        @Override public String getOrCreateInstallationSecret() { return "shpi_test"; }
        @Override public String getDeviceCredential() { return credential; }
        @Override public String getServerOrigin() { return origin; }
        @Override public boolean isEnrolled() { return credential != null && !credential.isEmpty(); }
        @Override public void saveDeviceBinding(String id, String cred, String orig) {
            deviceId = id; credential = cred; origin = orig;
        }
        @Override public void updateDeviceCredential(String cred) { credential = cred; }
        @Override public void clearDeviceBinding() {
            clearCount += 1;
            deviceId = null;
            credential = null;
            pendingStopShareId = null;
        }
        @Override public String getPendingStopShareId() { return pendingStopShareId; }
        @Override public void setPendingStopShareId(String shareId) { pendingStopShareId = shareId; }
        @Override public void clearPendingStopShareId(String shareId) {
            if (pendingStopShareId != null && (shareId == null || shareId.isEmpty() || pendingStopShareId.equals(shareId))) {
                pendingStopShareId = null;
            }
        }
    }

    private static final class FakeWebSocket implements WebSocket {
        int closeCalls = 0;
        String lastCloseReason = null;

        @Override public Request request() { return new Request.Builder().url("https://souls.house/cable").build(); }
        @Override public long queueSize() { return 0L; }
        @Override public boolean send(String text) { return true; }
        @Override public boolean send(ByteString bytes) { return true; }
        @Override public boolean close(int code, String reason) {
            closeCalls += 1;
            lastCloseReason = reason;
            return true;
        }
        @Override public void cancel() {}
    }

    private static final class RecordingListener implements CompanionSocketClient.Listener {
        final List<Boolean> connectionStates = new ArrayList<>();
        final List<String> photoRequests = new ArrayList<>();
        final List<String> cancelledRequests = new ArrayList<>();
        final List<String> stoppedLocations = new ArrayList<>();
        final List<String> deviceControls = new ArrayList<>();

        @Override public void onConnectionStateChanged(boolean connected) { connectionStates.add(connected); }
        @Override public void onPhotoRequest(CompanionSocketClient.PhotoRequestPrompt prompt) { photoRequests.add(prompt.requestId); }
        @Override public void onPhotoRequestCancelled(String requestId) { cancelledRequests.add(requestId); }
        @Override public void onLocationStopped(String shareId) { stoppedLocations.add(shareId); }
        @Override public void onDeviceRevokedOrPaused(String reason) { deviceControls.add(reason); }
    }

    @Test
    public void staleSocketFramesCannotAffectReplacementConnectionAndCurrentFramesApply() {
        FakeBindingStore store = new FakeBindingStore();
        RecordingListener listener = new RecordingListener();
        CompanionSocketClient client = new CompanionSocketClient(store, listener);
        try {
            FakeWebSocket oldSocket = new FakeWebSocket();
            FakeWebSocket currentSocket = new FakeWebSocket();

            assertTrue(client.attachSocketForTest(oldSocket));
            client.handleCableFrame(oldSocket, "{\"message\":{\"type\":\"ready\"}}");
            assertTrue(client.isConnected());

            // Replace oldSocket with currentSocket.
            assertTrue(client.attachSocketForTest(currentSocket));
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"ready\"}}");
            assertTrue(client.isConnected());

            // Late frames on oldSocket must all be ignored: revoke, pause, reject_subscription,
            // photo request, cancel, and location stop.
            client.handleCableFrame(oldSocket, "{\"type\":\"reject_subscription\"}");
            client.handleCableFrame(oldSocket, "{\"message\":{\"type\":\"revoke\"}}");
            client.handleCableFrame(oldSocket, "{\"message\":{\"type\":\"pause\"}}");
            client.handleCableFrame(oldSocket, "{\"message\":{\"type\":\"phone_photo_request\",\"request_id\":\"stale-req\"}}");
            client.handleCableFrame(oldSocket, "{\"message\":{\"type\":\"phone_request_cancelled\",\"request_id\":\"stale-cancel\"}}");
            client.handleCableFrame(oldSocket, "{\"message\":{\"type\":\"phone_location_stopped\",\"share_id\":\"stale-share\"}}");

            assertTrue("stale frames must not clear current device binding", store.isEnrolled());
            assertEquals(0, store.clearCount);
            assertTrue("stale frames must not disconnect current socket", client.isConnected());
            assertEquals(0, currentSocket.closeCalls);
            assertTrue(listener.photoRequests.isEmpty());
            assertTrue(listener.cancelledRequests.isEmpty());
            assertTrue(listener.stoppedLocations.isEmpty());
            assertTrue(listener.deviceControls.isEmpty());

            // Frames on currentSocket still apply normally.
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"phone_photo_request\",\"request_id\":\"live-req\"}}");
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"phone_request_cancelled\",\"request_id\":\"live-cancel\"}}");
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"phone_location_stopped\",\"share_id\":\"live-share\"}}");
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"pause\"}}");
            assertEquals(List.of("live-req"), listener.photoRequests);
            assertEquals(List.of("live-cancel"), listener.cancelledRequests);
            assertEquals(List.of("live-share"), listener.stoppedLocations);
            assertEquals(List.of("pause"), listener.deviceControls);
            assertTrue(store.isEnrolled());

            // Current revoke clears binding, closes currentSocket, and notifies listener.
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"revoke\"}}");
            assertFalse(store.isEnrolled());
            assertEquals(1, store.clearCount);
            assertFalse(client.isConnected());
            assertEquals(1, currentSocket.closeCalls);
            assertEquals("device_revoked", currentSocket.lastCloseReason);
            assertEquals(List.of("pause", "revoke"), listener.deviceControls);
        } finally {
            client.shutdown();
        }
    }

    @Test
    public void currentRejectSubscriptionDisconnectsSameSocketAndIgnoresStale() {
        FakeBindingStore store = new FakeBindingStore();
        RecordingListener listener = new RecordingListener();
        CompanionSocketClient client = new CompanionSocketClient(store, listener);
        try {
            FakeWebSocket oldSocket = new FakeWebSocket();
            FakeWebSocket currentSocket = new FakeWebSocket();

            assertTrue(client.attachSocketForTest(oldSocket));
            assertTrue(client.attachSocketForTest(currentSocket));
            client.handleCableFrame(currentSocket, "{\"message\":{\"type\":\"ready\"}}");
            assertTrue(client.isConnected());

            // Stale reject_subscription is ignored.
            client.handleCableFrame(oldSocket, "{\"type\":\"reject_subscription\"}");
            assertTrue(client.isConnected());
            assertEquals(0, currentSocket.closeCalls);

            // Current reject_subscription disconnects currentSocket atomically.
            client.handleCableFrame(currentSocket, "{\"type\":\"reject_subscription\"}");
            assertFalse(client.isConnected());
            assertEquals(1, currentSocket.closeCalls);
            assertEquals("subscription_rejected", currentSocket.lastCloseReason);
        } finally {
            client.shutdown();
        }
    }
}
