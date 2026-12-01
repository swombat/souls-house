package house.souls.app;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.location.Location;
import android.location.LocationManager;
import android.net.Uri;
import android.os.Build;
import android.os.CancellationSignal;
import android.os.Handler;
import android.os.Looper;
import android.provider.MediaStore;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import androidx.activity.ComponentActivity;
import androidx.activity.result.ActivityResult;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.appcompat.app.AlertDialog;
import androidx.core.content.ContextCompat;
import androidx.core.content.FileProvider;
import androidx.core.location.LocationManagerCompat;
import androidx.webkit.JavaScriptReplyProxy;
import java.io.File;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;
import org.json.JSONArray;
import org.json.JSONObject;

/**
 * Native controller for phone enrolment and photo capture on Android.
 *
 * Security boundaries:
 * - Not registered on Capacitor's shared bridge; reachable ONLY through MainActivity's
 *   verified WebViewCompat.WebMessageListener ("housePhoneIngress") which enforces
 *   isMainFrame == true and exact caller sourceOrigin at native message ingress.
 * - Unavailable when WEB_MESSAGE_LISTENER is unsupported or legacy bridge is active.
 * - All credential-bearing native HTTP/WebSocket URLs use configuredOrigin from native config.
 * - Confirmation, camera capture, preview, and Send are owned by native UI and bound to
 *   the initiating request; preview decode failure blocks Send.
 */
final class HousePhonePlugin implements CompanionSocketClient.Listener {
    private final ComponentActivity activity;
    private final String configuredOrigin;
    private final Runnable onSignOutCallback;
    private final HousePhoneStore store;
    private final CompanionSocketClient client;
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final HouseLocationPolicy.Lifecycle locationLifecycle = new HouseLocationPolicy.Lifecycle();
    private final HousePhoneGuard.PromptCoordinator coordinator = new HousePhoneGuard.PromptCoordinator();

    private final ActivityResultLauncher<String> cameraPermissionLauncher;
    private final ActivityResultLauncher<Intent> cameraCaptureLauncher;
    private final ActivityResultLauncher<String[]> locationPermissionLauncher;

    private static final class PendingLocationAction {
        final String callId;
        final JavaScriptReplyProxy replyProxy;
        final String mode;
        final String duration;

        PendingLocationAction(String callId, JavaScriptReplyProxy replyProxy, String mode, String duration) {
            this.callId = callId;
            this.replyProxy = replyProxy;
            this.mode = mode;
            this.duration = duration;
        }
    }

    private volatile boolean cameraCaptureInFlight = false;
    private HousePhoneGuard.CaptureSession pendingPermissionSession;
    private HousePhoneGuard.CaptureSession pendingCaptureSession;
    private PendingLocationAction pendingLocationAction;
    private File pendingPhotoFile;
    private AlertDialog activeDialog;

    HousePhonePlugin(ComponentActivity activity, String configuredOrigin, Runnable onSignOutCallback) {
        this.activity = activity;
        this.configuredOrigin = configuredOrigin;
        this.onSignOutCallback = onSignOutCallback;
        try {
            this.store = new HousePhoneStore(activity.getApplicationContext());
            this.client = new CompanionSocketClient(store, this);
        } catch (Exception e) {
            throw new RuntimeException("Failed to initialize HousePhoneStore", e);
        }

        this.cameraPermissionLauncher = activity.registerForActivityResult(
            new ActivityResultContracts.RequestPermission(),
            this::handleCameraPermissionResult
        );
        this.cameraCaptureLauncher = activity.registerForActivityResult(
            new ActivityResultContracts.StartActivityForResult(),
            this::handleCameraResult
        );
        this.locationPermissionLauncher = activity.registerForActivityResult(
            new ActivityResultContracts.RequestMultiplePermissions(),
            this::handleLocationPermissionResult
        );
    }

    private Context getContext() {
        return activity.getApplicationContext();
    }

    void onStart() {
        if (store.isEnrolled()) {
            io.execute(client::connect);
        }
    }

    void onStop() {
        // Keep the foreground binding alive while the OS camera Activity is open;
        // disconnect on normal backgrounding so residents see phone_unavailable.
        if (!cameraCaptureInFlight) {
            io.execute(client::disconnect);
        }
    }

    void onDestroy() {
        locationLifecycle.stopUnconditionally();
        coordinator.clearAll();
        cleanupPendingPhoto();
        io.execute(client::shutdown);
        io.shutdown();
    }

    void rejectIngress(String rawJson, JavaScriptReplyProxy replyProxy, String errorMessage) {
        String id = "";
        try {
            if (rawJson != null) id = new JSONObject(rawJson).optString("id", "");
        } catch (Exception ignored) {}
        sendError(replyProxy, id, errorMessage);
    }

    void handleIngressMessage(String rawJson, JavaScriptReplyProxy replyProxy) {
        String id = "";
        try {
            JSONObject envelope = new JSONObject(rawJson != null ? rawJson : "{}");
            id = envelope.optString("id", "");
            String method = envelope.optString("method", "");
            JSONObject params = envelope.optJSONObject("params");
            if (params == null) params = new JSONObject();

            final String callId = id;
            switch (method) {
                case "getInstallationInfo":
                    handleGetInstallationInfo(callId, replyProxy);
                    break;
                case "completeEnrollment":
                    handleCompleteEnrollment(callId, params, replyProxy);
                    break;
                case "signOut":
                    handleSignOut(callId, replyProxy);
                    break;
                case "getStatus":
                    handleGetStatus(callId, replyProxy);
                    break;
                case "shareLocationOnce":
                    handleShareLocationOnce(callId, replyProxy);
                    break;
                case "startLiveLocation":
                    handleStartLiveLocation(callId, params, replyProxy);
                    break;
                case "stopLiveLocation":
                    handleStopLiveLocation(callId, params, replyProxy);
                    break;
                default:
                    sendError(replyProxy, callId, "Unknown method");
                    break;
            }
        } catch (Exception e) {
            sendError(replyProxy, id, "Invalid bridge request");
        }
    }

    private void handleGetInstallationInfo(String callId, JavaScriptReplyProxy replyProxy) {
        try {
            JSONObject ret = new JSONObject();
            ret.put("platform", "android");
            ret.put("installationDigest", store.getInstallationDigest());
            ret.put("deviceName", Build.MANUFACTURER + " " + Build.MODEL);
            ret.put("enrolled", store.isEnrolled());
            ret.put("deviceId", store.getDeviceId());
            ret.put("capabilities", new JSONArray().put("camera").put("location"));
            sendSuccess(replyProxy, callId, ret);
        } catch (Exception e) {
            sendError(replyProxy, callId, "Could not read installation info");
        }
    }

    private void handleCompleteEnrollment(String callId, JSONObject params, JavaScriptReplyProxy replyProxy) {
        String token = params.optString("enrollmentToken", "");
        String requestId = params.optString("deviceRequestId", "");
        if (token.isEmpty() || requestId.isEmpty()) {
            sendError(replyProxy, callId, "Missing enrollment parameters");
            return;
        }

        // Always redeem against the native configured origin, never a JS-provided URL.
        io.execute(() -> {
            try {
                String deviceId = client.redeemEnrollment(configuredOrigin, token, requestId);
                client.disconnect();
                client.connect();
                JSONObject ret = new JSONObject();
                ret.put("enrolled", true);
                ret.put("deviceId", deviceId);
                sendSuccess(replyProxy, callId, ret);
            } catch (Exception e) {
                sendError(replyProxy, callId, "Enrollment redemption failed");
            }
        });
    }

    private void handleSignOut(String callId, JavaScriptReplyProxy replyProxy) {
        locationLifecycle.stopUnconditionally();
        activity.runOnUiThread(this::dismissActiveUi);
        if (onSignOutCallback != null) {
            activity.runOnUiThread(onSignOutCallback);
        }
        HouseLocationService.stopUnconditionally(getContext());
        io.execute(() -> {
            client.revokeOnSignOut();
            try {
                JSONObject ret = new JSONObject();
                ret.put("signedOut", true);
                sendSuccess(replyProxy, callId, ret);
            } catch (Exception ignored) {}
        });
    }

    private void handleGetStatus(String callId, JavaScriptReplyProxy replyProxy) {
        try {
            JSONObject ret = new JSONObject();
            ret.put("enrolled", store.isEnrolled());
            ret.put("connected", client.isConnected());
            ret.put("deviceId", store.getDeviceId());
            sendSuccess(replyProxy, callId, ret);
        } catch (Exception e) {
            sendError(replyProxy, callId, "Could not read status");
        }
    }

    private void sendSuccess(JavaScriptReplyProxy replyProxy, String callId, JSONObject data) {
        if (replyProxy == null) return;
        try {
            JSONObject resp = new JSONObject();
            resp.put("id", callId);
            resp.put("ok", true);
            resp.put("data", data);
            activity.runOnUiThread(() -> replyProxy.postMessage(resp.toString()));
        } catch (Exception ignored) {}
    }

    private void sendError(JavaScriptReplyProxy replyProxy, String callId, String error) {
        if (replyProxy == null) return;
        try {
            JSONObject resp = new JSONObject();
            resp.put("id", callId);
            resp.put("ok", false);
            resp.put("error", error);
            activity.runOnUiThread(() -> replyProxy.postMessage(resp.toString()));
        } catch (Exception ignored) {}
    }

    @Override
    public void onConnectionStateChanged(boolean connected) {
        // Native foreground socket state; JS reads status on demand via verified ingress.
    }

    @Override
    public void onPhotoRequest(CompanionSocketClient.PhotoRequestPrompt prompt) {
        if (activity.isFinishing()) return;

        activity.runOnUiThread(() -> {
            if (prompt.isExpiredAt(System.currentTimeMillis())) return;
            if (coordinator.isSameActivePrompt(prompt.requestId)) return;

            dismissDialogOnly();
            cleanupPendingPhoto();
            pendingPermissionSession = null;
            pendingCaptureSession = null;
            long promptToken = coordinator.activate(prompt);

            StringBuilder msg = new StringBuilder();
            msg.append(prompt.residentName)
                .append(" is asking for a photo to send to ")
                .append(prompt.chatTitle)
                .append(".");
            if (prompt.reason != null && !prompt.reason.isEmpty()) {
                msg.append("\n\n\"").append(prompt.reason).append("\"");
            }
            msg.append("\n\nYou decide whether to take and send a photo.");

            activeDialog = new AlertDialog.Builder(activity)
                .setTitle("Photo request")
                .setMessage(msg.toString())
                .setCancelable(false)
                .setPositiveButton("Take photo", (d, w) -> requestCameraAndCapture(prompt.requestId))
                .setNegativeButton("Decline", (d, w) -> declinePromptIfCurrent(prompt.requestId, promptToken))
                .create();
            activeDialog.show();

            // Acknowledge showing the prompt once it is actually visible on screen.
            io.execute(() -> client.ackPhotoRequest(prompt.requestId));
        });
    }

    @Override
    public void onPhotoRequestCancelled(String requestId) {
        activity.runOnUiThread(() -> {
            if (coordinator.cancel(requestId)) {
                dismissDialogOnly();
                cleanupPendingPhoto();
                pendingPermissionSession = null;
                pendingCaptureSession = null;
            }
        });
    }

    @Override
    public void onDeviceRevokedOrPaused(String reason) {
        locationLifecycle.stopUnconditionally();
        HouseLocationService.stopUnconditionally(getContext());
        activity.runOnUiThread(this::dismissActiveUi);
    }

    @Override
    public void onLocationStopped(String shareId) {
        locationLifecycle.handleStop(shareId);
        HouseLocationService.stopIfMatches(getContext(), shareId);
    }

    private void handleShareLocationOnce(String callId, JavaScriptReplyProxy replyProxy) {
        if (!store.isEnrolled()) {
            sendError(replyProxy, callId, "Phone is not enrolled yet");
            return;
        }
        if (hasLocationPermission()) {
            captureAndShareOnce(callId, replyProxy);
        } else {
            requestLocationPermissions(new PendingLocationAction(callId, replyProxy, "once", null), false);
        }
    }

    private void handleStartLiveLocation(String callId, JSONObject params, JavaScriptReplyProxy replyProxy) {
        if (!store.isEnrolled()) {
            sendError(replyProxy, callId, "Phone is not enrolled yet");
            return;
        }
        String duration = params.optString("duration", "1h");
        if (!HouseLocationPolicy.isValidDuration(duration)) {
            sendError(replyProxy, callId, "Invalid live location duration");
            return;
        }
        boolean needRuntimeNotification = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
            && ContextCompat.checkSelfPermission(getContext(), Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED;
        if (hasLocationPermission() && !needRuntimeNotification) {
            if (!HouseLocationService.canShowLiveNotification(getContext())) {
                sendError(
                    replyProxy,
                    callId,
                    "Enable notifications for this app so the persistent 'Sharing live location' indicator and Stop button can be shown."
                );
                return;
            }
            startLiveLocationNow(callId, duration, replyProxy);
        } else {
            requestLocationPermissions(new PendingLocationAction(callId, replyProxy, "live", duration), true);
        }
    }

    private void handleStopLiveLocation(String callId, JSONObject params, JavaScriptReplyProxy replyProxy) {
        String shareId = params.optString("shareId", "");
        locationLifecycle.handleStop(shareId);
        HouseLocationService.stopIfMatches(getContext(), shareId);
        io.execute(() -> {
            boolean serverCleared = true;
            if (!shareId.isEmpty()) {
                CompanionSocketClient.LocationResult res = client.stopLocation(shareId);
                serverCleared = HouseLocationPolicy.shouldClearPendingStop(res.ok, res.statusCode);
                if (serverCleared) {
                    store.clearPendingStopShareId(shareId);
                } else {
                    store.setPendingStopShareId(shareId);
                }
            }
            try {
                JSONObject ret = new JSONObject();
                ret.put("stopped", true);
                ret.put("serverCleared", serverCleared);
                sendSuccess(replyProxy, callId, ret);
            } catch (Exception ignored) {}
        });
    }

    private boolean hasLocationPermission() {
        return ContextCompat.checkSelfPermission(getContext(), Manifest.permission.ACCESS_FINE_LOCATION)
                == PackageManager.PERMISSION_GRANTED
            || ContextCompat.checkSelfPermission(getContext(), Manifest.permission.ACCESS_COARSE_LOCATION)
                == PackageManager.PERMISSION_GRANTED;
    }

    private void requestLocationPermissions(PendingLocationAction action, boolean includeNotifications) {
        activity.runOnUiThread(() -> {
            if (pendingLocationAction != null) {
                sendError(pendingLocationAction.replyProxy, pendingLocationAction.callId, "Superseded by another location request");
            }
            pendingLocationAction = action;
            List<String> perms = new ArrayList<>();
            perms.add(Manifest.permission.ACCESS_FINE_LOCATION);
            perms.add(Manifest.permission.ACCESS_COARSE_LOCATION);
            if (includeNotifications && Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                perms.add(Manifest.permission.POST_NOTIFICATIONS);
            }
            locationPermissionLauncher.launch(perms.toArray(new String[0]));
        });
    }

    private void handleLocationPermissionResult(Map<String, Boolean> results) {
        PendingLocationAction action = pendingLocationAction;
        pendingLocationAction = null;
        if (action == null) return;

        if (!hasLocationPermission()) {
            sendError(action.replyProxy, action.callId, "Location permission is required to share your location.");
            return;
        }
        if ("live".equals(action.mode)) {
            if (!HouseLocationService.canShowLiveNotification(getContext())) {
                sendError(
                    action.replyProxy,
                    action.callId,
                    "Enable notifications for this app so the persistent 'Sharing live location' indicator and Stop button can be shown."
                );
                return;
            }
            startLiveLocationNow(action.callId, action.duration, action.replyProxy);
        } else {
            captureAndShareOnce(action.callId, action.replyProxy);
        }
    }

    private void captureAndShareOnce(String callId, JavaScriptReplyProxy replyProxy) {
        activity.runOnUiThread(() -> {
            LocationManager lm = (LocationManager) getContext().getSystemService(Context.LOCATION_SERVICE);
            if (lm == null) {
                sendError(replyProxy, callId, "Location services are unavailable on this device.");
                return;
            }
            String provider = pickLocationProvider(lm);
            if (provider == null) {
                sendError(replyProxy, callId, "Turn on Location in Android settings to share your location.");
                return;
            }
            CancellationSignal signal = new CancellationSignal();
            try {
                LocationManagerCompat.getCurrentLocation(
                    lm,
                    provider,
                    signal,
                    ContextCompat.getMainExecutor(getContext()),
                    location -> {
                        Location fix = location != null ? location : findRecentLastKnownLocation(lm);
                        if (fix == null) {
                            sendError(replyProxy, callId, "Could not get a current GPS fix — check that Location is on.");
                            return;
                        }
                        final double lat = fix.getLatitude();
                        final double lng = fix.getLongitude();
                        final Double acc = fix.hasAccuracy() ? (double) fix.getAccuracy() : null;
                        final long ts = fix.getTime() > 0L ? fix.getTime() : System.currentTimeMillis();
                        final String iso = HouseLocationPolicy.formatIsoUtc(ts);
                        io.execute(() -> {
                            CompanionSocketClient.LocationResult res = client.shareLocationOnce(lat, lng, acc, iso);
                            replyLocationResult(callId, replyProxy, res);
                        });
                    }
                );
            } catch (SecurityException e) {
                sendError(replyProxy, callId, "Location permission is required to share your location.");
            }
        });
    }

    private void startLiveLocationNow(String callId, String duration, JavaScriptReplyProxy replyProxy) {
        if (!HouseLocationService.canShowLiveNotification(getContext())) {
            sendError(
                replyProxy,
                callId,
                "Enable notifications for this app so the persistent 'Sharing live location' indicator and Stop button can be shown."
            );
            return;
        }
        LocationManager lm = (LocationManager) getContext().getSystemService(Context.LOCATION_SERVICE);
        if (lm == null || pickLocationProvider(lm) == null) {
            sendError(replyProxy, callId, "Turn on Location in Android settings to share live location.");
            return;
        }

        final long startGen = locationLifecycle.beginRequest();
        // Never publish a cached fix before the foreground service actually enters foreground
        // and registers live location updates.
        io.execute(() -> {
            CompanionSocketClient.LocationResult res = client.startLiveLocation(duration, null, null, null, null);
            if (!res.ok || res.shareId == null || res.shareId.isEmpty()) {
                sendError(replyProxy, callId, friendlyLocationError(res.code));
                return;
            }
            final String shareId = res.shareId;
            if (!locationLifecycle.canAcceptStart(startGen, shareId)) {
                cleanupOrphanedServerShare(shareId);
                sendError(replyProxy, callId, "Location sharing was stopped.");
                return;
            }

            final long expiresMs = HouseLocationPolicy.parseIsoEpochMs(res.expiresAtIso);
            final HouseLocationPolicy.StartHandoff handoff = new HouseLocationPolicy.StartHandoff();
            final Runnable timeout = () -> {
                if (!handoff.onTimeout()) return;
                locationLifecycle.handleStop(shareId);
                HouseLocationService.stopIfMatches(getContext(), shareId);
                io.execute(() -> cleanupOrphanedServerShare(shareId));
                sendError(replyProxy, callId, "Live location service did not start in time.");
            };
            mainHandler.postDelayed(timeout, 10_000L);

            HouseLocationService.startLive(getContext(), shareId, expiresMs, new HouseLocationService.StartCallback() {
                @Override
                public void onStarted() {
                    HouseLocationPolicy.StartHandoff.Outcome outcome = handoff.onServiceStarted();
                    mainHandler.removeCallbacks(timeout);
                    if (outcome == HouseLocationPolicy.StartHandoff.Outcome.STOP_LATE_SERVICE) {
                        HouseLocationService.stopIfMatches(getContext(), shareId);
                        return;
                    }
                    if (outcome != HouseLocationPolicy.StartHandoff.Outcome.ACCEPTED) return;
                    if (!locationLifecycle.acceptStart(startGen, shareId)) {
                        HouseLocationService.stopIfMatches(getContext(), shareId);
                        io.execute(() -> cleanupOrphanedServerShare(shareId));
                        sendError(replyProxy, callId, "Location sharing was stopped.");
                        return;
                    }
                    replyLocationResult(callId, replyProxy, res);
                }

                @Override
                public void onFailed(String reason) {
                    if (!handoff.onServiceFailed()) return;
                    mainHandler.removeCallbacks(timeout);
                    locationLifecycle.handleStop(shareId);
                    io.execute(() -> cleanupOrphanedServerShare(shareId));
                    sendError(replyProxy, callId, reason != null && !reason.isEmpty() ? reason : "Could not start live location.");
                }
            });
        });
    }

    private void cleanupOrphanedServerShare(String shareId) {
        if (shareId == null || shareId.isEmpty()) return;
        CompanionSocketClient.LocationResult stopRes = client.stopLocation(shareId);
        if (!HouseLocationPolicy.shouldClearPendingStop(stopRes.ok, stopRes.statusCode)) {
            store.setPendingStopShareId(shareId);
        }
    }

    private void replyLocationResult(
        String callId,
        JavaScriptReplyProxy replyProxy,
        CompanionSocketClient.LocationResult res
    ) {
        if (!res.ok || res.shareId == null || res.shareId.isEmpty()) {
            sendError(replyProxy, callId, friendlyLocationError(res.code));
            return;
        }
        try {
            JSONObject ret = new JSONObject();
            ret.put("active", true);
            ret.put("shareId", res.shareId);
            if (res.expiresAtIso != null && !res.expiresAtIso.isEmpty()) {
                ret.put("expiresAt", res.expiresAtIso);
            }
            sendSuccess(replyProxy, callId, ret);
        } catch (Exception e) {
            sendError(replyProxy, callId, "Could not serialize location status");
        }
    }

    private static String friendlyLocationError(String code) {
        if ("no_residents_allowed".equals(code)) {
            return "Allow at least one resident to see location first.";
        }
        if ("device_unavailable".equals(code) || "paused".equals(code)) {
            return "This phone is paused or unavailable.";
        }
        if ("capability_unavailable".equals(code)) {
            return "Location capability is not enabled for this phone yet.";
        }
        if ("network_error".equals(code)) {
            return "Could not reach the server to update location.";
        }
        return "Could not update location sharing.";
    }

    private String pickLocationProvider(LocationManager lm) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
                && lm.getAllProviders().contains(LocationManager.FUSED_PROVIDER)) {
            return LocationManager.FUSED_PROVIDER;
        }
        if (lm.isProviderEnabled(LocationManager.GPS_PROVIDER)) {
            return LocationManager.GPS_PROVIDER;
        }
        if (lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)) {
            return LocationManager.NETWORK_PROVIDER;
        }
        return null;
    }

    private Location findRecentLastKnownLocation(LocationManager lm) {
        if (!hasLocationPermission()) return null;
        long cutoff = System.currentTimeMillis() - 120_000L;
        Location best = null;
        for (String provider : new String[] { LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER }) {
            try {
                Location loc = lm.getLastKnownLocation(provider);
                if (loc != null && loc.getTime() >= cutoff) {
                    if (best == null || loc.getTime() > best.getTime()) {
                        best = loc;
                    }
                }
            } catch (SecurityException | IllegalArgumentException ignored) {}
        }
        return best;
    }

    private void requestCameraAndCapture(String requestId) {
        HousePhoneGuard.CaptureSession session = coordinator.beginCapture(requestId, System.currentTimeMillis());
        if (session == null) {
            cleanupPendingPhoto();
            return;
        }
        if (ContextCompat.checkSelfPermission(getContext(), Manifest.permission.CAMERA)
                == PackageManager.PERMISSION_GRANTED) {
            launchNativeCamera(session);
        } else {
            pendingPermissionSession = session;
            cameraPermissionLauncher.launch(Manifest.permission.CAMERA);
        }
    }

    private void handleCameraPermissionResult(Boolean granted) {
        HousePhoneGuard.CaptureSession session = pendingPermissionSession;
        pendingPermissionSession = null;
        if (session == null) return;

        // If cancelled, replaced, or expired while the permission dialog was open, discard silently.
        if (coordinator.validateSession(session, System.currentTimeMillis()) == null) {
            return;
        }
        if (Boolean.TRUE.equals(granted)) {
            launchNativeCamera(session);
        } else {
            declineSession(session);
        }
    }

    private void launchNativeCamera(HousePhoneGuard.CaptureSession session) {
        if (coordinator.validateSession(session, System.currentTimeMillis()) == null) return;

        try {
            File dir = new File(getContext().getCacheDir(), "phone_photos");
            if (!dir.exists()) dir.mkdirs();
            cleanupPendingPhoto();
            File captureFile = new File(dir, "capture_" + session.token + "_" + System.currentTimeMillis() + ".jpg");
            pendingPhotoFile = captureFile;
            pendingCaptureSession = session;
            Uri photoUri = FileProvider.getUriForFile(
                getContext(),
                getContext().getPackageName() + ".fileprovider",
                captureFile
            );
            Intent intent = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
            intent.putExtra(MediaStore.EXTRA_OUTPUT, photoUri);
            intent.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            cameraCaptureInFlight = true;
            cameraCaptureLauncher.launch(intent);
        } catch (Exception e) {
            cameraCaptureInFlight = false;
            pendingCaptureSession = null;
            cleanupPendingPhoto();
            declineSession(session);
        }
    }

    private void handleCameraResult(ActivityResult result) {
        cameraCaptureInFlight = false;
        HousePhoneGuard.CaptureSession session = pendingCaptureSession;
        File capturedFile = pendingPhotoFile;
        pendingCaptureSession = null;

        // Validate capture still belongs to the active, unexpired initiating request.
        CompanionSocketClient.PhotoRequestPrompt prompt =
            coordinator.validateSession(session, System.currentTimeMillis());
        if (prompt == null) {
            if (capturedFile != null) {
                //noinspection ResultOfMethodCallIgnored
                capturedFile.delete();
                if (pendingPhotoFile == capturedFile) pendingPhotoFile = null;
            }
            return;
        }
        if (result.getResultCode() != Activity.RESULT_OK || capturedFile == null || !capturedFile.exists() || capturedFile.length() == 0) {
            cleanupPendingPhoto();
            declineSession(session);
            return;
        }
        showSendConfirmationDialog(prompt, session, capturedFile);
    }

    private void showSendConfirmationDialog(
        CompanionSocketClient.PhotoRequestPrompt prompt,
        HousePhoneGuard.CaptureSession session,
        File photoFile
    ) {
        if (activity.isFinishing()) return;
        if (coordinator.validateSession(session, System.currentTimeMillis()) == null) {
            cleanupPendingPhoto();
            return;
        }

        LinearLayout container = new LinearLayout(activity);
        container.setOrientation(LinearLayout.VERTICAL);
        int pad = (int) (16 * activity.getResources().getDisplayMetrics().density);
        container.setPadding(pad, pad, pad, pad);

        Bitmap bitmap = BitmapFactory.decodeFile(photoFile.getAbsolutePath());
        boolean previewDecoded = bitmap != null;

        TextView note = new TextView(activity);
        if (previewDecoded) {
            ImageView preview = new ImageView(activity);
            preview.setAdjustViewBounds(true);
            preview.setMaxHeight((int) (320 * activity.getResources().getDisplayMetrics().density));
            preview.setImageBitmap(bitmap);
            container.addView(preview);
            note.setPadding(0, pad / 2, 0, 0);
            note.setText("Send this photo to " + prompt.chatTitle + " for " + prompt.residentName + "?");
        } else {
            cleanupPendingPhoto();
            note.setText("Could not preview captured photo. You can retake or cancel.");
        }
        container.addView(note);

        AlertDialog.Builder builder = new AlertDialog.Builder(activity)
            .setTitle("Review photo")
            .setView(container)
            .setCancelable(false)
            .setNeutralButton("Retake", (d, w) -> requestCameraAndCapture(prompt.requestId))
            .setNegativeButton("Cancel", (d, w) -> declineSession(session));

        // Never offer Send if the preview image failed to decode.
        if (previewDecoded) {
            builder.setPositiveButton("Send to " + prompt.chatTitle, (d, w) -> {
                if (coordinator.canSend(session, true, System.currentTimeMillis())) {
                    sendCapturedPhoto(prompt, session, photoFile);
                } else {
                    cleanupPendingPhoto();
                }
            });
        }

        dismissDialogOnly();
        activeDialog = builder.create();
        activeDialog.show();
    }

    private void sendCapturedPhoto(
        CompanionSocketClient.PhotoRequestPrompt prompt,
        HousePhoneGuard.CaptureSession session,
        File photoFile
    ) {
        io.execute(() -> {
            CompanionSocketClient.ApiResult res = client.uploadPhoto(prompt.requestId, photoFile);
            //noinspection ResultOfMethodCallIgnored
            photoFile.delete();
            activity.runOnUiThread(() -> {
                if (pendingPhotoFile == photoFile) pendingPhotoFile = null;
                coordinator.clearIfMatches(prompt.requestId, session.token);
                if (!res.ok && !activity.isFinishing()) {
                    new AlertDialog.Builder(activity)
                        .setTitle("Photo not sent")
                        .setMessage("This request was cancelled, revoked, or expired. Your photo was not sent.")
                        .setPositiveButton("OK", null)
                        .show();
                }
            });
        });
    }

    private void declinePromptIfCurrent(String requestId, long promptToken) {
        if (coordinator.clearIfMatches(requestId, promptToken)) {
            dismissDialogOnly();
            cleanupPendingPhoto();
            io.execute(() -> client.declinePhotoRequest(requestId));
        }
    }

    private void declineSession(HousePhoneGuard.CaptureSession session) {
        if (session != null && coordinator.clearIfMatches(session.requestId, session.token)) {
            dismissDialogOnly();
            cleanupPendingPhoto();
            io.execute(() -> client.declinePhotoRequest(session.requestId));
        }
    }

    private void dismissDialogOnly() {
        if (activeDialog != null && activeDialog.isShowing()) {
            activeDialog.dismiss();
        }
        activeDialog = null;
    }

    private void dismissActiveUi() {
        dismissDialogOnly();
        coordinator.clearAll();
        pendingPermissionSession = null;
        pendingCaptureSession = null;
        cleanupPendingPhoto();
    }

    private void cleanupPendingPhoto() {
        if (pendingPhotoFile != null) {
            //noinspection ResultOfMethodCallIgnored
            pendingPhotoFile.delete();
            pendingPhotoFile = null;
        }
    }
}
