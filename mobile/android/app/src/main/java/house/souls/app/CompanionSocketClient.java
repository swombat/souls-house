package house.souls.app;

import android.util.Log;
import java.io.File;
import java.io.IOException;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;
import okhttp3.MediaType;
import okhttp3.MultipartBody;
import okhttp3.OkHttpClient;
import okhttp3.Request;
import okhttp3.RequestBody;
import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Native HTTP + ActionCable CompanionChannel client.
 * Owns device credential rotation, WebSocket lifecycle, and photo request actions.
 */
final class CompanionSocketClient {
    private static final String TAG = "HousePhoneSocket";
    private static final MediaType JSON_TYPE = MediaType.get("application/json; charset=utf-8");
    private static final MediaType JPEG_TYPE = MediaType.get("image/jpeg");

    interface Listener {
        void onConnectionStateChanged(boolean connected);
        void onPhotoRequest(PhotoRequestPrompt prompt);
        void onPhotoRequestCancelled(String requestId);
        void onLocationStopped(String shareId);
        void onDeviceRevokedOrPaused(String reason);
    }

    interface BindingStore {
        String getOrCreateInstallationSecret();
        String getDeviceCredential();
        String getServerOrigin();
        boolean isEnrolled();
        void saveDeviceBinding(String deviceId, String deviceCredential, String serverOrigin);
        void updateDeviceCredential(String deviceCredential);
        void clearDeviceBinding();
        String getPendingStopShareId();
        void setPendingStopShareId(String shareId);
        void clearPendingStopShareId(String shareId);
    }

    static final class PhotoRequestPrompt {
        final String requestId;
        final String residentName;
        final String chatTitle;
        final String reason;
        final long deadlineEpochMs;

        PhotoRequestPrompt(String requestId, String residentName, String chatTitle, String reason, long deadlineEpochMs) {
            this.requestId = requestId;
            this.residentName = residentName;
            this.chatTitle = chatTitle;
            this.reason = reason;
            this.deadlineEpochMs = deadlineEpochMs;
        }

        boolean isExpiredAt(long nowMs) {
            return deadlineEpochMs > 0 && nowMs >= deadlineEpochMs;
        }
    }

    static long parseDeadlineMs(String iso) {
        if (iso == null || iso.trim().isEmpty()) return 0L;
        try {
            return java.time.Instant.parse(iso.trim()).toEpochMilli();
        } catch (Exception ignored) {
            return 0L;
        }
    }

    static final class ApiResult {
        final boolean ok;
        final int statusCode;
        final String code;

        ApiResult(boolean ok, int statusCode, String code) {
            this.ok = ok;
            this.statusCode = statusCode;
            this.code = code;
        }
    }

    static final class LocationResult {
        final boolean ok;
        final int statusCode;
        final String code;
        final String shareId;
        final String expiresAtIso;

        LocationResult(boolean ok, int statusCode, String code, String shareId, String expiresAtIso) {
            this.ok = ok;
            this.statusCode = statusCode;
            this.code = code;
            this.shareId = shareId;
            this.expiresAtIso = expiresAtIso;
        }
    }

    private final BindingStore store;
    private final Listener listener;
    private final OkHttpClient http;
    private final ScheduledExecutorService reconnectExecutor = Executors.newSingleThreadScheduledExecutor();
    private final CompanionReconnectGate reconnectGate = new CompanionReconnectGate();
    private WebSocket socket;
    private ScheduledFuture<?> reconnectFuture;

    CompanionSocketClient(BindingStore store, Listener listener) {
        this.store = store;
        this.listener = listener;
        this.http = new OkHttpClient.Builder()
            .connectTimeout(15, TimeUnit.SECONDS)
            .readTimeout(0, TimeUnit.MILLISECONDS)
            .pingInterval(25, TimeUnit.SECONDS)
            .build();
    }

    boolean isConnected() {
        return reconnectGate.isConnected();
    }

    String redeemEnrollment(String serverOrigin, String enrollmentToken, String deviceRequestId) throws Exception {
        JSONObject payload = new JSONObject();
        payload.put("enrollment_token", enrollmentToken);
        payload.put("installation_secret", store.getOrCreateInstallationSecret());
        payload.put("device_request_id", deviceRequestId);

        Request req = new Request.Builder()
            .url(serverOrigin + "/api/v1/companion/phone/enroll")
            .post(RequestBody.create(payload.toString(), JSON_TYPE))
            .build();
        try (Response resp = http.newCall(req).execute()) {
            String body = resp.body() != null ? resp.body().string() : "";
            if (!resp.isSuccessful()) {
                throw new IOException("Enrollment failed with HTTP " + resp.code());
            }
            JSONObject json = new JSONObject(body);
            String deviceId = json.getString("device_id");
            String credential = json.getString("device_credential");
            store.saveDeviceBinding(deviceId, credential, serverOrigin);
            return deviceId;
        }
    }

    void revokeOnSignOut() {
        disconnect();
        String credential = store.getDeviceCredential();
        String origin = store.getServerOrigin();
        store.clearDeviceBinding();
        if (credential == null || origin == null) {
            return;
        }
        Request req = new Request.Builder()
            .url(origin + "/api/v1/companion/revoke")
            .header("Authorization", "Bearer " + credential)
            .post(RequestBody.create("", JSON_TYPE))
            .build();
        try (Response ignored = http.newCall(req).execute()) {
            // Best-effort server-side sign-out revocation.
        } catch (Exception e) {
            Log.w(TAG, "Best-effort sign-out revoke failed", e);
        }
    }

    void connect() {
        final long generation;
        synchronized (this) {
            if (!store.isEnrolled()) {
                return;
            }
            cancelReconnectLocked();
            if (socket != null) {
                return;
            }
            generation = reconnectGate.requestForegroundConnect();
        }
        connectWithGeneration(generation);
    }

    private void connectForRetry(long expectedGeneration) {
        synchronized (this) {
            if (!reconnectGate.canStartRetry(expectedGeneration) || socket != null || !store.isEnrolled()) {
                return;
            }
        }
        connectWithGeneration(expectedGeneration);
    }

    private synchronized void connectWithGeneration(long expectedGeneration) {
        if (!reconnectGate.isActiveGeneration(expectedGeneration) || socket != null || !store.isEnrolled()) {
            return;
        }
        String origin = store.getServerOrigin();
        String credential = store.getDeviceCredential();
        if (origin == null || credential == null) {
            return;
        }
        try {
            JSONObject payload = new JSONObject();
            payload.put("request_id", UUID.randomUUID().toString());
            payload.put("capabilities", new JSONArray().put("camera").put("location"));
            Request sessionReq = new Request.Builder()
                .url(origin + "/api/v1/companion/session")
                .header("Authorization", "Bearer " + credential)
                .post(RequestBody.create(payload.toString(), JSON_TYPE))
                .build();
            String ticket;
            try (Response resp = http.newCall(sessionReq).execute()) {
                String body = resp.body() != null ? resp.body().string() : "";
                if (resp.code() == 401) {
                    reconnectGate.requestDisconnect();
                    store.clearDeviceBinding();
                    listener.onDeviceRevokedOrPaused("revoked");
                    return;
                }
                if (resp.code() == 423) {
                    reconnectGate.requestDisconnect();
                    listener.onDeviceRevokedOrPaused("paused");
                    return;
                }
                if (resp.code() == 409) {
                    // Inside the 60s credential-rotation recovery window: request a fresh
                    // one-use ActionCable ticket using the current credential so foreground
                    // reconnects happen immediately instead of stalling for 60s.
                    ticket = fetchCableTicketLocked(origin, credential);
                    if (ticket == null) {
                        scheduleReconnectLocked(expectedGeneration);
                        return;
                    }
                } else if (!resp.isSuccessful()) {
                    Log.w(TAG, "Session creation failed: HTTP " + resp.code());
                    scheduleReconnectLocked(expectedGeneration);
                    return;
                } else {
                    JSONObject json = new JSONObject(body);
                    String rotated = json.getString("device_credential");
                    ticket = json.getString("cable_ticket");
                    // Persist rotated credential immediately before opening the socket.
                    store.updateDeviceCredential(rotated);
                }
            }

            flushPendingStop();
            if (!reconnectGate.isActiveGeneration(expectedGeneration) || socket != null) {
                return;
            }

            String wsUrl = origin.replaceFirst("^https://", "wss://").replaceFirst("^http://", "ws://") + "/cable";
            Request wsReq = new Request.Builder()
                .url(wsUrl)
                .header("Sec-WebSocket-Protocol", "actioncable-v1-json, souls-house.companion." + ticket)
                .build();
            WebSocket opened = http.newWebSocket(wsReq, new WebSocketListener() {
                @Override
                public void onOpen(WebSocket webSocket, Response response) {
                    try {
                        JSONObject sub = new JSONObject();
                        sub.put("command", "subscribe");
                        sub.put("identifier", "{\"channel\":\"CompanionChannel\"}");
                        webSocket.send(sub.toString());
                    } catch (Exception e) {
                        Log.w(TAG, "Subscribe send failed", e);
                    }
                }

                @Override
                public void onMessage(WebSocket webSocket, String text) {
                    handleCableFrame(webSocket, text);
                }

                @Override
                public void onClosed(WebSocket webSocket, int code, String reason) {
                    markDisconnected(webSocket);
                }

                @Override
                public void onFailure(WebSocket webSocket, Throwable t, Response response) {
                    Log.w(TAG, "Companion socket failure", t);
                    markDisconnected(webSocket);
                }
            });
            if (reconnectGate.onSocketOpened(expectedGeneration, opened)) {
                socket = opened;
            } else {
                opened.close(1000, "stale_connect");
            }
        } catch (Exception e) {
            Log.w(TAG, "Companion connect error", e);
            scheduleReconnectLocked(expectedGeneration);
        }
    }

    private String fetchCableTicketLocked(String origin, String credential) throws Exception {
        JSONObject payload = new JSONObject();
        payload.put("capabilities", new JSONArray().put("camera").put("location"));
        Request ticketReq = new Request.Builder()
            .url(origin + "/api/v1/companion/ticket")
            .header("Authorization", "Bearer " + credential)
            .post(RequestBody.create(payload.toString(), JSON_TYPE))
            .build();
        try (Response resp = http.newCall(ticketReq).execute()) {
            String body = resp.body() != null ? resp.body().string() : "";
            if (resp.code() == 401) {
                reconnectGate.requestDisconnect();
                store.clearDeviceBinding();
                listener.onDeviceRevokedOrPaused("revoked");
                return null;
            }
            if (resp.code() == 423) {
                reconnectGate.requestDisconnect();
                listener.onDeviceRevokedOrPaused("paused");
                return null;
            }
            if (!resp.isSuccessful()) {
                Log.w(TAG, "Ticket refresh failed: HTTP " + resp.code());
                return null;
            }
            return new JSONObject(body).getString("cable_ticket");
        }
    }

    void disconnect() {
        boolean wasConnected = reconnectGate.requestDisconnect();
        synchronized (this) {
            cancelReconnectLocked();
            if (socket != null && !reconnectGate.isCurrentSocket(socket)) {
                WebSocket ws = socket;
                socket = null;
                ws.close(1000, "foreground_closed");
            }
            if (wasConnected && !reconnectGate.isConnected()) {
                listener.onConnectionStateChanged(false);
            }
        }
    }

    /**
     * Atomically validates that {@code expectedSocket} is still the active socket
     * and disconnects it under the same monitor without a lock boundary.
     */
    private void disconnectSocketLocked(WebSocket expectedSocket, String closeReason) {
        if (socket != expectedSocket || !reconnectGate.isCurrentSocket(expectedSocket)) {
            return;
        }
        boolean wasConnected = reconnectGate.requestDisconnect();
        cancelReconnectLocked();
        socket = null;
        expectedSocket.close(1000, closeReason);
        if (wasConnected) {
            listener.onConnectionStateChanged(false);
        }
    }

    /**
     * Package-private test hook to install a fake active WebSocket without network I/O.
     */
    synchronized boolean attachSocketForTest(WebSocket fakeSocket) {
        if (socket != null) {
            reconnectGate.requestDisconnect();
            socket = null;
        }
        long gen = reconnectGate.requestForegroundConnect();
        if (reconnectGate.onSocketOpened(gen, fakeSocket)) {
            socket = fakeSocket;
            return true;
        }
        return false;
    }

    synchronized void shutdown() {
        disconnect();
        reconnectExecutor.shutdownNow();
    }

    private void cancelReconnectLocked() {
        if (reconnectFuture != null) {
            reconnectFuture.cancel(false);
            reconnectFuture = null;
        }
    }

    private void scheduleReconnectLocked(long expectedGeneration) {
        if (reconnectExecutor.isShutdown() || !store.isEnrolled()) {
            return;
        }
        long delaySec = reconnectGate.nextRetryDelaySeconds(expectedGeneration);
        if (delaySec < 0L) {
            return;
        }
        cancelReconnectLocked();
        reconnectFuture = reconnectExecutor.schedule(
            () -> connectForRetry(expectedGeneration),
            delaySec,
            TimeUnit.SECONDS
        );
    }

    private synchronized void markDisconnected(WebSocket ws) {
        CompanionReconnectGate.SocketCloseResult result = reconnectGate.onSocketClosed(ws);
        if (!result.wasCurrent) {
            return;
        }
        if (socket == ws) {
            socket = null;
        }
        if (result.wasConnected) {
            listener.onConnectionStateChanged(false);
        }
        if (result.shouldScheduleReconnect && store.isEnrolled()) {
            scheduleReconnectLocked(result.failedGeneration);
        }
    }

    void handleCableFrame(WebSocket ws, String text) {
        try {
            JSONObject frame = new JSONObject(text);
            String frameType = frame.optString("type", "");
            if ("ping".equals(frameType) || "welcome".equals(frameType) || "confirm_subscription".equals(frameType)) {
                return;
            }
            if ("reject_subscription".equals(frameType)) {
                synchronized (this) {
                    disconnectSocketLocked(ws, "subscription_rejected");
                }
                return;
            }
            JSONObject message = frame.optJSONObject("message");
            if (message == null) {
                return;
            }
            String type = message.optString("type", "");
            synchronized (this) {
                if ("ready".equals(type)) {
                    if (socket != ws || !reconnectGate.onReady(ws)) {
                        return;
                    }
                    listener.onConnectionStateChanged(true);
                    return;
                }
                if (socket != ws || !reconnectGate.isCurrentSocket(ws)) {
                    return;
                }
                if ("phone_photo_request".equals(type)) {
                    String requestId = message.optString("request_id", "");
                    if (!requestId.isEmpty()) {
                        listener.onPhotoRequest(new PhotoRequestPrompt(
                            requestId,
                            message.optString("resident_name", "A resident"),
                            message.optString("chat_title", "this conversation"),
                            message.optString("reason", ""),
                            parseDeadlineMs(message.optString("deadline", ""))
                        ));
                    }
                } else if ("phone_request_cancelled".equals(type)) {
                    listener.onPhotoRequestCancelled(message.optString("request_id", ""));
                } else if ("phone_location_stopped".equals(type)) {
                    listener.onLocationStopped(message.optString("share_id", ""));
                } else if ("pause".equals(type)) {
                    listener.onDeviceRevokedOrPaused(type);
                } else if ("revoke".equals(type)) {
                    store.clearDeviceBinding();
                    disconnectSocketLocked(ws, "device_revoked");
                    listener.onDeviceRevokedOrPaused(type);
                }
            }
        } catch (Exception e) {
            Log.w(TAG, "Failed to parse ActionCable frame", e);
        }
    }

    ApiResult ackPhotoRequest(String requestId) {
        return postEmpty("/api/v1/companion/phone/photo_requests/" + requestId + "/ack");
    }

    ApiResult declinePhotoRequest(String requestId) {
        return postEmpty("/api/v1/companion/phone/photo_requests/" + requestId + "/decline");
    }

    ApiResult uploadPhoto(String requestId, File jpegFile) {
        String origin = store.getServerOrigin();
        String credential = store.getDeviceCredential();
        if (origin == null || credential == null) {
            return new ApiResult(false, 401, "unauthorized");
        }
        RequestBody body = new MultipartBody.Builder()
            .setType(MultipartBody.FORM)
            .addFormDataPart("file", "photo.jpg", RequestBody.create(jpegFile, JPEG_TYPE))
            .build();
        Request req = new Request.Builder()
            .url(origin + "/api/v1/companion/phone/photo_requests/" + requestId + "/photo")
            .header("Authorization", "Bearer " + credential)
            .post(body)
            .build();
        return executeApiCall(req);
    }

    LocationResult shareLocationOnce(double latitude, double longitude, Double accuracyMeters, String capturedAtIso) {
        try {
            JSONObject payload = new JSONObject();
            payload.put("mode", "once");
            payload.put("latitude", latitude);
            payload.put("longitude", longitude);
            if (accuracyMeters != null) payload.put("accuracy_meters", accuracyMeters);
            if (capturedAtIso != null && !capturedAtIso.isEmpty()) payload.put("captured_at", capturedAtIso);
            return executeLocationPost(payload);
        } catch (Exception e) {
            return new LocationResult(false, 0, "invalid_payload", "", "");
        }
    }

    LocationResult startLiveLocation(
        String duration,
        Double latitude,
        Double longitude,
        Double accuracyMeters,
        String capturedAtIso
    ) {
        try {
            JSONObject payload = new JSONObject();
            payload.put("mode", "live");
            payload.put("share_action", "start");
            payload.put("duration", duration);
            if (latitude != null && longitude != null) {
                payload.put("latitude", latitude);
                payload.put("longitude", longitude);
                if (accuracyMeters != null) payload.put("accuracy_meters", accuracyMeters);
                if (capturedAtIso != null && !capturedAtIso.isEmpty()) payload.put("captured_at", capturedAtIso);
            }
            return executeLocationPost(payload);
        } catch (Exception e) {
            return new LocationResult(false, 0, "invalid_payload", "", "");
        }
    }

    LocationResult updateLiveLocation(
        String shareId,
        double latitude,
        double longitude,
        Double accuracyMeters,
        String capturedAtIso
    ) {
        try {
            JSONObject payload = new JSONObject();
            payload.put("mode", "live");
            payload.put("share_id", shareId);
            payload.put("latitude", latitude);
            payload.put("longitude", longitude);
            if (accuracyMeters != null) payload.put("accuracy_meters", accuracyMeters);
            if (capturedAtIso != null && !capturedAtIso.isEmpty()) payload.put("captured_at", capturedAtIso);
            return executeLocationPost(payload);
        } catch (Exception e) {
            return new LocationResult(false, 0, "invalid_payload", "", "");
        }
    }

    LocationResult stopLocation(String shareId) {
        String origin = store.getServerOrigin();
        String credential = store.getDeviceCredential();
        if (origin == null || credential == null) {
            return new LocationResult(false, 401, "unauthorized", "", "");
        }
        try {
            JSONObject payload = new JSONObject();
            payload.put("share_id", shareId != null ? shareId : "");
            Request req = new Request.Builder()
                .url(origin + "/api/v1/companion/phone/location")
                .header("Authorization", "Bearer " + credential)
                .delete(RequestBody.create(payload.toString(), JSON_TYPE))
                .build();
            return executeLocationCall(req);
        } catch (Exception e) {
            return new LocationResult(false, 0, "network_error", "", "");
        }
    }

    private LocationResult executeLocationPost(JSONObject payload) {
        String origin = store.getServerOrigin();
        String credential = store.getDeviceCredential();
        if (origin == null || credential == null) {
            return new LocationResult(false, 401, "unauthorized", "", "");
        }
        Request req = new Request.Builder()
            .url(origin + "/api/v1/companion/phone/location")
            .header("Authorization", "Bearer " + credential)
            .post(RequestBody.create(payload.toString(), JSON_TYPE))
            .build();
        return executeLocationCall(req);
    }

    private LocationResult executeLocationCall(Request req) {
        try (Response resp = http.newCall(req).execute()) {
            String body = resp.body() != null ? resp.body().string() : "";
            String code = "";
            String shareId = "";
            String expiresAt = "";
            if (!body.isEmpty()) {
                try {
                    JSONObject json = new JSONObject(body);
                    code = json.optString("code", json.optString("error", ""));
                    shareId = json.optString("share_id", "");
                    expiresAt = json.optString("expires_at", "");
                } catch (Exception ignored) {
                    // Non-JSON response body
                }
            }
            return new LocationResult(resp.isSuccessful(), resp.code(), code, shareId, expiresAt);
        } catch (Exception e) {
            Log.w(TAG, "Location API call failed");
            return new LocationResult(false, 0, "network_error", "", "");
        }
    }

    void flushPendingStop() {
        String pending = store.getPendingStopShareId();
        if (pending == null || pending.isEmpty()) return;
        LocationResult res = stopLocation(pending);
        if (HouseLocationPolicy.shouldClearPendingStop(res.ok, res.statusCode)) {
            store.clearPendingStopShareId(pending);
        }
    }

    private ApiResult postEmpty(String path) {
        String origin = store.getServerOrigin();
        String credential = store.getDeviceCredential();
        if (origin == null || credential == null) {
            return new ApiResult(false, 401, "unauthorized");
        }
        Request req = new Request.Builder()
            .url(origin + path)
            .header("Authorization", "Bearer " + credential)
            .post(RequestBody.create("", JSON_TYPE))
            .build();
        return executeApiCall(req);
    }

    private ApiResult executeApiCall(Request req) {
        try (Response resp = http.newCall(req).execute()) {
            String body = resp.body() != null ? resp.body().string() : "";
            String code = "";
            if (!body.isEmpty()) {
                try {
                    code = new JSONObject(body).optString("code", "");
                } catch (Exception ignored) {
                    // Non-JSON error body
                }
            }
            return new ApiResult(resp.isSuccessful(), resp.code(), code);
        } catch (Exception e) {
            Log.w(TAG, "Photo request API call failed", e);
            return new ApiResult(false, 0, "network_error");
        }
    }
}
