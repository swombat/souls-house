package house.souls.app;

import android.Manifest;
import android.app.Activity;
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
import java.net.URI;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Custom Capacitor plugin for phone enrolment and native photo capture.
 *
 * Security boundaries:
 * - Installation secret and device credential never leave Keystore / native code.
 * - Every JS method verifies the WebView is on the configured app host.
 * - Confirmation, camera capture, preview, and Send are owned by native UI;
 *   no general camera or filesystem API is exposed to WebView JS.
 */
@CapacitorPlugin(name = "HousePhone")
public class HousePhonePlugin extends Plugin implements CompanionSocketClient.Listener {
    private HousePhoneStore store;
    private CompanionSocketClient client;
    private final ExecutorService io = Executors.newSingleThreadExecutor();

    private ActivityResultLauncher<String> cameraPermissionLauncher;
    private ActivityResultLauncher<Intent> cameraCaptureLauncher;

    private volatile boolean cameraCaptureInFlight = false;
    private CompanionSocketClient.PhotoRequestPrompt activePrompt;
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
                granted -> {
                    if (granted && activePrompt != null) {
                        launchNativeCamera();
                    } else {
                        declineActivePrompt();
                    }
                }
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
        cleanupPendingPhoto();
        if (client != null) {
            io.execute(() -> client.disconnect());
        }
        io.shutdown();
    }

    @PluginMethod
    public void getInstallationInfo(PluginCall call) {
        if (!verifyAllowedOrigin(call, null)) return;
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
        String token = call.getString("enrollmentToken");
        String requestId = call.getString("deviceRequestId");
        String origin = call.getString("serverOrigin");
        if (token == null || requestId == null || origin == null) {
            call.reject("Missing enrollment parameters");
            return;
        }
        if (!verifyAllowedOrigin(call, origin)) return;

        io.execute(() -> {
            try {
                String deviceId = client.redeemEnrollment(origin, token, requestId);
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
        if (!verifyAllowedOrigin(call, null)) return;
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
        if (!verifyAllowedOrigin(call, null)) return;
        JSObject ret = new JSObject();
        ret.put("enrolled", store.isEnrolled());
        ret.put("connected", client.isConnected());
        ret.put("deviceId", store.getDeviceId());
        call.resolve(ret);
    }

    private boolean verifyAllowedOrigin(PluginCall call, String explicitOrigin) {
        try {
            String configuredUrl = getBridge().getConfig().getServerUrl();
            if (configuredUrl == null || configuredUrl.isEmpty()) {
                call.reject("App server URL not configured");
                return false;
            }
            String allowedHost = URI.create(configuredUrl).getHost();
            String currentUrl = getBridge().getWebView().getUrl();
            String currentHost = currentUrl != null ? URI.create(currentUrl).getHost() : null;
            if (allowedHost == null || !allowedHost.equalsIgnoreCase(currentHost)) {
                call.reject("Bridge unavailable for this origin");
                return false;
            }
            if (explicitOrigin != null) {
                URI target = URI.create(explicitOrigin);
                if (!"https".equalsIgnoreCase(target.getScheme()) && !"http".equalsIgnoreCase(target.getScheme())) {
                    call.reject("Invalid server origin");
                    return false;
                }
                if (!allowedHost.equalsIgnoreCase(target.getHost())) {
                    call.reject("Server origin mismatch");
                    return false;
                }
            }
            return true;
        } catch (Exception e) {
            call.reject("Origin verification failed", e);
            return false;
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
            if (activePrompt != null && activePrompt.requestId.equals(prompt.requestId)) {
                return;
            }
            dismissActiveUi();
            activePrompt = prompt;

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
                .setPositiveButton("Take photo", (d, w) -> requestCameraAndCapture())
                .setNegativeButton("Decline", (d, w) -> declineActivePrompt())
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
            if (activePrompt != null && (requestId == null || requestId.isEmpty() || activePrompt.requestId.equals(requestId))) {
                dismissActiveUi();
            }
        });
    }

    @Override
    public void onDeviceRevokedOrPaused(String reason) {
        Activity activity = getActivity();
        if (activity == null) return;
        activity.runOnUiThread(this::dismissActiveUi);
    }

    private void requestCameraAndCapture() {
        if (ContextCompat.checkSelfPermission(getContext(), Manifest.permission.CAMERA)
                == PackageManager.PERMISSION_GRANTED) {
            launchNativeCamera();
        } else if (cameraPermissionLauncher != null) {
            cameraPermissionLauncher.launch(Manifest.permission.CAMERA);
        } else {
            declineActivePrompt();
        }
    }

    private void launchNativeCamera() {
        Activity activity = getActivity();
        if (activity == null || cameraCaptureLauncher == null || activePrompt == null) return;

        try {
            File dir = new File(getContext().getCacheDir(), "phone_photos");
            if (!dir.exists()) dir.mkdirs();
            cleanupPendingPhoto();
            pendingPhotoFile = new File(dir, "capture_" + System.currentTimeMillis() + ".jpg");
            Uri photoUri = FileProvider.getUriForFile(
                getContext(),
                getContext().getPackageName() + ".fileprovider",
                pendingPhotoFile
            );
            Intent intent = new Intent(MediaStore.ACTION_IMAGE_CAPTURE);
            intent.putExtra(MediaStore.EXTRA_OUTPUT, photoUri);
            intent.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION);
            cameraCaptureInFlight = true;
            cameraCaptureLauncher.launch(intent);
        } catch (Exception e) {
            cameraCaptureInFlight = false;
            declineActivePrompt();
        }
    }

    private void handleCameraResult(ActivityResult result) {
        cameraCaptureInFlight = false;
        if (activePrompt == null) {
            cleanupPendingPhoto();
            return;
        }
        if (result.getResultCode() != Activity.RESULT_OK || pendingPhotoFile == null || !pendingPhotoFile.exists() || pendingPhotoFile.length() == 0) {
            declineActivePrompt();
            return;
        }
        showSendConfirmationDialog(activePrompt, pendingPhotoFile);
    }

    private void showSendConfirmationDialog(CompanionSocketClient.PhotoRequestPrompt prompt, File photoFile) {
        Activity activity = getActivity();
        if (activity == null || activity.isFinishing()) return;

        LinearLayout container = new LinearLayout(activity);
        container.setOrientation(LinearLayout.VERTICAL);
        int pad = (int) (16 * activity.getResources().getDisplayMetrics().density);
        container.setPadding(pad, pad, pad, pad);

        Bitmap bitmap = BitmapFactory.decodeFile(photoFile.getAbsolutePath());
        if (bitmap != null) {
            ImageView preview = new ImageView(activity);
            preview.setAdjustViewBounds(true);
            preview.setMaxHeight((int) (320 * activity.getResources().getDisplayMetrics().density));
            preview.setImageBitmap(bitmap);
            container.addView(preview);
        }

        TextView note = new TextView(activity);
        note.setPadding(0, pad / 2, 0, 0);
        note.setText("Send this photo to " + prompt.chatTitle + " for " + prompt.residentName + "?");
        container.addView(note);

        activeDialog = new AlertDialog.Builder(activity)
            .setTitle("Review photo")
            .setView(container)
            .setCancelable(false)
            .setPositiveButton("Send to " + prompt.chatTitle, (d, w) -> sendCapturedPhoto(prompt, photoFile))
            .setNeutralButton("Retake", (d, w) -> launchNativeCamera())
            .setNegativeButton("Cancel", (d, w) -> declineActivePrompt())
            .create();
        activeDialog.show();
    }

    private void sendCapturedPhoto(CompanionSocketClient.PhotoRequestPrompt prompt, File photoFile) {
        io.execute(() -> {
            CompanionSocketClient.ApiResult res = client.uploadPhoto(prompt.requestId, photoFile);
            Activity activity = getActivity();
            if (activity != null) {
                activity.runOnUiThread(() -> {
                    cleanupPendingPhoto();
                    activePrompt = null;
                    if (!res.ok && !activity.isFinishing()) {
                        new AlertDialog.Builder(activity)
                            .setTitle("Photo not sent")
                            .setMessage("This request was cancelled, revoked, or expired. Your photo was not sent.")
                            .setPositiveButton("OK", null)
                            .show();
                    }
                });
            } else {
                cleanupPendingPhoto();
                activePrompt = null;
            }
        });
    }

    private void declineActivePrompt() {
        CompanionSocketClient.PhotoRequestPrompt prompt = activePrompt;
        dismissActiveUi();
        if (prompt != null) {
            io.execute(() -> client.declinePhotoRequest(prompt.requestId));
        }
    }

    private void dismissActiveUi() {
        if (activeDialog != null && activeDialog.isShowing()) {
            activeDialog.dismiss();
        }
        activeDialog = null;
        activePrompt = null;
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
