package house.souls.app;

import android.Manifest;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.net.Uri;
import android.os.Build;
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
import androidx.webkit.JavaScriptReplyProxy;
import java.io.File;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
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
    private final HousePhoneStore store;
    private final CompanionSocketClient client;
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final HousePhoneGuard.PromptCoordinator coordinator = new HousePhoneGuard.PromptCoordinator();

    private final ActivityResultLauncher<String> cameraPermissionLauncher;
    private final ActivityResultLauncher<Intent> cameraCaptureLauncher;

    private volatile boolean cameraCaptureInFlight = false;
    private HousePhoneGuard.CaptureSession pendingPermissionSession;
    private HousePhoneGuard.CaptureSession pendingCaptureSession;
    private File pendingPhotoFile;
    private AlertDialog activeDialog;

    HousePhonePlugin(ComponentActivity activity, String configuredOrigin) {
        this.activity = activity;
        this.configuredOrigin = configuredOrigin;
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
        coordinator.clearAll();
        cleanupPendingPhoto();
        io.execute(client::disconnect);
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
        activity.runOnUiThread(this::dismissActiveUi);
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
