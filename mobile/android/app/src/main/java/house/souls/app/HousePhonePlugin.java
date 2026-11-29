package house.souls.app;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.net.Uri;
import android.os.Build;
import android.os.Looper;
import android.provider.MediaStore;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;
import androidx.activity.result.ActivityResult;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts;
import androidx.appcompat.app.AlertDialog;
import androidx.core.content.ContextCompat;
import androidx.core.content.FileProvider;
import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import java.io.File;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/**
 * Custom Capacitor plugin for phone enrolment and native photo capture.
 *
 * Security boundaries:
 * - Installation secret and device credential never leave Keystore / native code.
 * - Every JS method verifies the WebView document's full origin (scheme, host,
 *   effective port; HTTPS required in release builds) against native config.
 * - All credential-bearing native HTTP/WebSocket URLs are constructed strictly
 *   from native configuration, never from JS-provided URLs.
 * - Confirmation, camera capture, preview, and Send are owned by native UI and
 *   bound to the initiating request; preview decode failure blocks Send.
 */
@CapacitorPlugin(name = "HousePhone")
public class HousePhonePlugin extends Plugin implements CompanionSocketClient.Listener {
    private HousePhoneStore store;
    private CompanionSocketClient client;
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final HousePhoneGuard.PromptCoordinator coordinator = new HousePhoneGuard.PromptCoordinator();

    private ActivityResultLauncher<String> cameraPermissionLauncher;
    private ActivityResultLauncher<Intent> cameraCaptureLauncher;

    private volatile boolean cameraCaptureInFlight = false;
    private HousePhoneGuard.CaptureSession pendingPermissionSession;
    private HousePhoneGuard.CaptureSession pendingCaptureSession;
    private File pendingPhotoFile;
    private AlertDialog activeDialog;

    @Override
    public void load() {
        try {
            store = new HousePhoneStore(getContext());
            client = new CompanionSocketClient(store, this);
        } catch (Exception e) {
            throw new RuntimeException("Failed to initialize HousePhoneStore", e);
        }

        Activity activity = getActivity();
        if (activity instanceof androidx.activity.ComponentActivity) {
            androidx.activity.ComponentActivity comp = (androidx.activity.ComponentActivity) activity;
            cameraPermissionLauncher = comp.registerForActivityResult(
                new ActivityResultContracts.RequestPermission(),
                this::handleCameraPermissionResult
            );
            cameraCaptureLauncher = comp.registerForActivityResult(
                new ActivityResultContracts.StartActivityForResult(),
                this::handleCameraResult
            );
        }
    }

    @Override
    protected void handleOnStart() {
        super.handleOnStart();
        if (store != null && store.isEnrolled()) {
            io.execute(() -> client.connect());
        }
    }

    @Override
    protected void handleOnStop() {
        super.handleOnStop();
        // Keep the foreground binding alive while the OS camera Activity is open;
        // disconnect on normal backgrounding so residents see phone_unavailable.
        if (!cameraCaptureInFlight && client != null) {
            io.execute(() -> client.disconnect());
        }
    }

    @Override
    protected void handleOnDestroy() {
        super.handleOnDestroy();
        coordinator.clearAll();
        cleanupPendingPhoto();
        if (client != null) {
            io.execute(() -> client.disconnect());
        }
        io.shutdown();
    }

    @PluginMethod
    public void getInstallationInfo(PluginCall call) {
        if (requireTrustedOrigin(call) == null) return;
        try {
            JSObject ret = new JSObject();
            ret.put("platform", "android");
            ret.put("installationDigest", store.getInstallationDigest());
            ret.put("deviceName", Build.MANUFACTURER + " " + Build.MODEL);
            ret.put("enrolled", store.isEnrolled());
            ret.put("deviceId", store.getDeviceId());
            call.resolve(ret);
        } catch (Exception e) {
            call.reject("Could not read installation info", e);
        }
    }

    @PluginMethod
    public void completeEnrollment(PluginCall call) {
        String configuredOrigin = requireTrustedOrigin(call);
        if (configuredOrigin == null) return;

        String token = call.getString("enrollmentToken");
        String requestId = call.getString("deviceRequestId");
        if (token == null || token.isEmpty() || requestId == null || requestId.isEmpty()) {
            call.reject("Missing enrollment parameters");
            return;
        }

        // Always redeem against the native configured origin, never a JS-provided URL.
        io.execute(() -> {
            try {
                String deviceId = client.redeemEnrollment(configuredOrigin, token, requestId);
                client.disconnect();
                client.connect();
                JSObject ret = new JSObject();
                ret.put("enrolled", true);
                ret.put("deviceId", deviceId);
                call.resolve(ret);
            } catch (Exception e) {
                call.reject("Enrollment redemption failed", e);
            }
        });
    }

    @PluginMethod
    public void signOut(PluginCall call) {
        if (requireTrustedOrigin(call) == null) return;
        dismissActiveUi();
        io.execute(() -> {
            client.revokeOnSignOut();
            JSObject ret = new JSObject();
            ret.put("signedOut", true);
            call.resolve(ret);
        });
    }

    @PluginMethod
    public void getStatus(PluginCall call) {
        if (requireTrustedOrigin(call) == null) return;
        JSObject ret = new JSObject();
        ret.put("enrolled", store.isEnrolled());
        ret.put("connected", client.isConnected());
        ret.put("deviceId", store.getDeviceId());
        call.resolve(ret);
    }

    private boolean isDebuggableBuild() {
        return (getContext().getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
    }

    private String readWebViewUrlOnMainThread() {
        if (getBridge() == null || getBridge().getWebView() == null) return null;
        if (Looper.myLooper() == Looper.getMainLooper()) {
            return getBridge().getWebView().getUrl();
        }
        Activity activity = getActivity();
        if (activity == null) return null;
        AtomicReference<String> ref = new AtomicReference<>(null);
        CountDownLatch latch = new CountDownLatch(1);
        activity.runOnUiThread(() -> {
            try {
                ref.set(getBridge().getWebView().getUrl());
            } finally {
                latch.countDown();
            }
        });
        try {
            latch.await(2, TimeUnit.SECONDS);
        } catch (InterruptedException ignored) {
            Thread.currentThread().interrupt();
        }
        return ref.get();
    }

    /**
     * Verifies the WebView top-level document's exact origin (scheme, host, effective port)
     * matches the native Capacitor server.url (HTTPS mandatory in release builds) and returns
     * the normalized native origin for credential-bearing requests.
     */
    private String requireTrustedOrigin(PluginCall call) {
        try {
            boolean requireHttps = !isDebuggableBuild();
            String configuredUrl = getBridge() != null ? getBridge().getConfig().getServerUrl() : null;
            String normalizedOrigin = HousePhoneGuard.configuredNormalizedOrigin(configuredUrl, requireHttps);
            if (normalizedOrigin == null) {
                call.reject("App server URL not configured");
                return null;
            }
            String currentUrl = readWebViewUrlOnMainThread();
            if (!HousePhoneGuard.isAllowedDocumentUrl(currentUrl, configuredUrl, requireHttps)) {
                call.reject("Bridge unavailable for this origin");
                return null;
            }
            return normalizedOrigin;
        } catch (Exception e) {
            call.reject("Origin verification failed", e);
            return null;
        }
    }

    @Override
    public void onConnectionStateChanged(boolean connected) {
        JSObject payload = new JSObject();
        payload.put("connected", connected);
        notifyListeners("connectionState", payload);
    }

    @Override
    public void onPhotoRequest(CompanionSocketClient.PhotoRequestPrompt prompt) {
        Activity activity = getActivity();
        if (activity == null || activity.isFinishing()) return;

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
        Activity activity = getActivity();
        if (activity == null) return;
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
        Activity activity = getActivity();
        if (activity == null) return;
        activity.runOnUiThread(this::dismissActiveUi);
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
        } else if (cameraPermissionLauncher != null) {
            pendingPermissionSession = session;
            cameraPermissionLauncher.launch(Manifest.permission.CAMERA);
        } else {
            declineSession(session);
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
        Activity activity = getActivity();
        if (activity == null || cameraCaptureLauncher == null) return;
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
        Activity activity = getActivity();
        if (activity == null || activity.isFinishing()) return;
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
            Activity activity = getActivity();
            if (activity != null) {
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
            } else {
                if (pendingPhotoFile == photoFile) pendingPhotoFile = null;
                coordinator.clearIfMatches(prompt.requestId, session.token);
            }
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
