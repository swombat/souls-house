package house.souls.app;

import android.content.Context;
import android.content.SharedPreferences;
import android.util.Base64;
import androidx.security.crypto.EncryptedSharedPreferences;
import androidx.security.crypto.MasterKey;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;

/**
 * Keystore-backed storage for the phone installation secret and device credential.
 * Neither value is ever returned to WebView JavaScript.
 */
final class HousePhoneStore implements CompanionSocketClient.BindingStore {
    private static final String PREFS_NAME = "house_phone_secure_v1";
    private static final String KEY_INSTALL_SECRET = "installation_secret";
    private static final String KEY_DEVICE_CREDENTIAL = "device_credential";
    private static final String KEY_DEVICE_ID = "device_id";
    private static final String KEY_SERVER_ORIGIN = "server_origin";
    private static final String KEY_PENDING_STOP_SHARE_ID = "pending_stop_share_id";

    private final SharedPreferences prefs;

    HousePhoneStore(Context context) throws Exception {
        MasterKey masterKey = new MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build();
        this.prefs = EncryptedSharedPreferences.create(
            context,
            PREFS_NAME,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        );
    }

    @Override
    public synchronized String getOrCreateInstallationSecret() {
        String existing = prefs.getString(KEY_INSTALL_SECRET, null);
        if (existing != null && !existing.isEmpty()) {
            return existing;
        }
        byte[] bytes = new byte[32];
        new SecureRandom().nextBytes(bytes);
        String encoded = Base64.encodeToString(bytes, Base64.URL_SAFE | Base64.NO_WRAP | Base64.NO_PADDING);
        String secret = "shpi_" + encoded;
        prefs.edit().putString(KEY_INSTALL_SECRET, secret).apply();
        return secret;
    }

    String getInstallationDigest() throws Exception {
        String secret = getOrCreateInstallationSecret();
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        byte[] digest = sha.digest(secret.getBytes(StandardCharsets.UTF_8));
        StringBuilder hex = new StringBuilder(digest.length * 2);
        for (byte b : digest) {
            hex.append(String.format("%02x", b));
        }
        return hex.toString();
    }

    @Override
    public synchronized String getDeviceCredential() {
        return prefs.getString(KEY_DEVICE_CREDENTIAL, null);
    }

    synchronized String getDeviceId() {
        return prefs.getString(KEY_DEVICE_ID, null);
    }

    @Override
    public synchronized String getServerOrigin() {
        return prefs.getString(KEY_SERVER_ORIGIN, null);
    }

    @Override
    public synchronized boolean isEnrolled() {
        String cred = getDeviceCredential();
        return cred != null && !cred.isEmpty();
    }

    @Override
    public synchronized void saveDeviceBinding(String deviceId, String deviceCredential, String serverOrigin) {
        prefs.edit()
            .putString(KEY_DEVICE_ID, deviceId)
            .putString(KEY_DEVICE_CREDENTIAL, deviceCredential)
            .putString(KEY_SERVER_ORIGIN, serverOrigin)
            .apply();
    }

    @Override
    public synchronized void updateDeviceCredential(String deviceCredential) {
        prefs.edit().putString(KEY_DEVICE_CREDENTIAL, deviceCredential).apply();
    }

    @Override
    public synchronized void clearDeviceBinding() {
        prefs.edit()
            .remove(KEY_DEVICE_ID)
            .remove(KEY_DEVICE_CREDENTIAL)
            .remove(KEY_PENDING_STOP_SHARE_ID)
            .apply();
    }

    @Override
    public synchronized String getPendingStopShareId() {
        return prefs.getString(KEY_PENDING_STOP_SHARE_ID, null);
    }

    @Override
    public synchronized void setPendingStopShareId(String shareId) {
        if (shareId == null || shareId.isEmpty()) return;
        prefs.edit().putString(KEY_PENDING_STOP_SHARE_ID, shareId).apply();
    }

    @Override
    public synchronized void clearPendingStopShareId(String shareId) {
        String current = prefs.getString(KEY_PENDING_STOP_SHARE_ID, null);
        if (current != null && (shareId == null || shareId.isEmpty() || current.equals(shareId))) {
            prefs.edit().remove(KEY_PENDING_STOP_SHARE_ID).apply();
        }
    }
}
