package house.souls.app;

import android.Manifest;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.text.format.DateFormat;
import android.util.Log;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;
import androidx.core.app.ServiceCompat;
import androidx.core.content.ContextCompat;
import java.util.Date;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * Foreground service for owner-initiated live location sharing on Android.
 *
 * - Runs ONLY while an active live share exists; returns START_NOT_STICKY so
 *   force-quitting the app never silently restarts tracking.
 * - Shows a persistent "Sharing live location" notification with a Stop button.
 * - Binds every update and stop to activeShareId; halts immediately on expiry
 *   or server refusal (409/401/403/423). Never logs GPS coordinates.
 */
public final class HouseLocationService extends Service implements LocationListener {
    private static final String TAG = "HouseLocationService";
    static final String CHANNEL_ID = "house_location_live";
    private static final int NOTIFICATION_ID = 4102;
    private static final int PENDING_STOP_NOTIFICATION_ID = 4103;

    static final String ACTION_START = "house.souls.app.action.START_LIVE_LOCATION";
    static final String ACTION_STOP = "house.souls.app.action.STOP_LIVE_LOCATION";
    static final String ACTION_STOP_FROM_NOTIFICATION = "house.souls.app.action.STOP_LIVE_LOCATION_NOTIFICATION";
    static final String EXTRA_SHARE_ID = "share_id";
    static final String EXTRA_EXPIRES_AT_MS = "expires_at_ms";

    interface StartCallback {
        void onStarted();
        void onFailed(String reason);
    }

    private static final ConcurrentHashMap<String, StartCallback> pendingStartAcks = new ConcurrentHashMap<>();
    private static volatile String activeShareId = null;

    @Nullable
    static String getActiveShareId() {
        return activeShareId;
    }

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private LocationManager locationManager;
    private HousePhoneStore store;
    private CompanionSocketClient client;
    private long expiresAtEpochMs = 0L;
    private long lastUploadEpochMs = 0L;
    private Runnable expiryRunnable;

    static void ensureChannel(Context context) {
        if (context == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return;
        NotificationManager nm = context.getSystemService(NotificationManager.class);
        if (nm != null && nm.getNotificationChannel(CHANNEL_ID) == null) {
            NotificationChannel channel = new NotificationChannel(
                CHANNEL_ID,
                "Live location sharing",
                NotificationManager.IMPORTANCE_LOW
            );
            channel.setDescription("Shown while you are actively sharing live location.");
            channel.setShowBadge(false);
            nm.createNotificationChannel(channel);
        }
    }

    static boolean canShowLiveNotification(Context context) {
        if (context == null) return false;
        ensureChannel(context);
        boolean runtimeGranted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU
            || ContextCompat.checkSelfPermission(context, Manifest.permission.POST_NOTIFICATIONS)
                == PackageManager.PERMISSION_GRANTED;
        boolean appEnabled = NotificationManagerCompat.from(context).areNotificationsEnabled();
        boolean channelEnabled = true;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManager nm = context.getSystemService(NotificationManager.class);
            NotificationChannel ch = nm != null ? nm.getNotificationChannel(CHANNEL_ID) : null;
            channelEnabled = ch != null && ch.getImportance() != NotificationManager.IMPORTANCE_NONE;
        }
        return HouseLocationPolicy.canShowLiveNotification(runtimeGranted, appEnabled, channelEnabled);
    }

    static void startLive(Context context, String shareId, long expiresAtEpochMs, StartCallback callback) {
        if (context == null || shareId == null || shareId.isEmpty()) {
            if (callback != null) callback.onFailed("Missing share identifier");
            return;
        }
        if (callback != null) {
            pendingStartAcks.put(shareId, callback);
        }
        Intent intent = new Intent(context.getApplicationContext(), HouseLocationService.class);
        intent.setAction(ACTION_START);
        intent.putExtra(EXTRA_SHARE_ID, shareId);
        intent.putExtra(EXTRA_EXPIRES_AT_MS, expiresAtEpochMs);
        try {
            ContextCompat.startForegroundService(context.getApplicationContext(), intent);
        } catch (Exception e) {
            Log.w(TAG, "Foreground service start refused by OS", e);
            notifyStartFailed(shareId, "Keep the app open while starting live location.");
        }
    }

    private static void notifyStartSucceeded(String shareId) {
        StartCallback cb = pendingStartAcks.remove(shareId);
        if (cb != null) cb.onStarted();
    }

    private static void notifyStartFailed(String shareId, String reason) {
        if (shareId == null) return;
        StartCallback cb = pendingStartAcks.remove(shareId);
        if (cb != null) cb.onFailed(reason);
    }

    static void stopIfMatches(Context context, String shareId) {
        if (context == null) return;
        if (!HouseLocationPolicy.shouldStopForEvent(activeShareId, shareId)) {
            return;
        }
        Intent intent = new Intent(context.getApplicationContext(), HouseLocationService.class);
        intent.setAction(ACTION_STOP);
        if (shareId != null && !shareId.isEmpty()) {
            intent.putExtra(EXTRA_SHARE_ID, shareId);
        }
        try {
            context.getApplicationContext().startService(intent);
        } catch (Exception ignored) {
            context.getApplicationContext().stopService(new Intent(context.getApplicationContext(), HouseLocationService.class));
        }
    }

    static void stopUnconditionally(Context context) {
        stopIfMatches(context, null);
    }

    @Override
    public void onCreate() {
        super.onCreate();
        locationManager = (LocationManager) getSystemService(Context.LOCATION_SERVICE);
        try {
            store = new HousePhoneStore(getApplicationContext());
            client = new CompanionSocketClient(store, new CompanionSocketClient.Listener() {
                @Override public void onConnectionStateChanged(boolean connected) {}
                @Override public void onPhotoRequest(CompanionSocketClient.PhotoRequestPrompt prompt) {}
                @Override public void onPhotoRequestCancelled(String requestId) {}
                @Override public void onLocationStopped(String shareId) {}
                @Override public void onDeviceRevokedOrPaused(String reason) {}
            });
        } catch (Exception e) {
            Log.w(TAG, "Could not initialize HousePhoneStore in location service", e);
        }
        ensureChannel(this);
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent != null ? intent.getAction() : null;
        if (ACTION_STOP.equals(action)) {
            String targetId = intent.getStringExtra(EXTRA_SHARE_ID);
            if (activeShareId == null || HouseLocationPolicy.shouldStopForEvent(activeShareId, targetId)) {
                haltAndStopSelf();
            }
            return START_NOT_STICKY;
        }
        if (ACTION_STOP_FROM_NOTIFICATION.equals(action)) {
            String targetId = intent.getStringExtra(EXTRA_SHARE_ID);
            if (!HouseLocationPolicy.shouldStopForEvent(activeShareId, targetId)) {
                return START_NOT_STICKY;
            }
            final String stopId = targetId;
            haltAndStopSelf();
            if (client != null && stopId != null && !stopId.isEmpty()) {
                final Context appCtx = getApplicationContext();
                final HousePhoneStore localStore = store;
                final CompanionSocketClient localClient = client;
                Executors.newSingleThreadExecutor().execute(() -> {
                    CompanionSocketClient.LocationResult res = localClient.stopLocation(stopId);
                    if (HouseLocationPolicy.shouldClearPendingStop(res.ok, res.statusCode)) {
                        if (localStore != null) localStore.clearPendingStopShareId(stopId);
                    } else {
                        if (localStore != null) localStore.setPendingStopShareId(stopId);
                        showOfflineStopPendingNotification(appCtx);
                    }
                });
            }
            return START_NOT_STICKY;
        }
        if (!ACTION_START.equals(action)) {
            haltAndStopSelf();
            return START_NOT_STICKY;
        }

        String shareId = intent.getStringExtra(EXTRA_SHARE_ID);
        long expiresMs = intent.getLongExtra(EXTRA_EXPIRES_AT_MS, 0L);
        if (shareId == null || shareId.isEmpty() || locationManager == null || client == null) {
            notifyStartFailed(shareId, "Location service is unavailable on this phone.");
            haltAndStopSelf();
            return START_NOT_STICKY;
        }
        if (!hasLocationPermission()) {
            notifyStartFailed(shareId, "Location permission is required to share live location.");
            haltAndStopSelf();
            return START_NOT_STICKY;
        }
        if (!canShowLiveNotification(this)) {
            notifyStartFailed(shareId, "Enable notifications so the persistent live location indicator and Stop button can be shown.");
            haltAndStopSelf();
            return START_NOT_STICKY;
        }
        if (HouseLocationPolicy.isExpiredAt(expiresMs, System.currentTimeMillis())) {
            notifyStartFailed(shareId, "Live location share already expired.");
            haltAndStopSelf();
            return START_NOT_STICKY;
        }

        activeShareId = shareId;
        expiresAtEpochMs = expiresMs;
        lastUploadEpochMs = 0L;

        Notification notification = buildNotification(shareId, expiresMs);
        int fgType = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q
            ? ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            : 0;
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, fgType);
        } catch (Exception e) {
            Log.w(TAG, "Unable to enter foreground for live location", e);
            notifyStartFailed(shareId, "Could not start the foreground live location notification.");
            haltAndStopSelf();
            return START_NOT_STICKY;
        }

        if (!beginLocationUpdates()) {
            notifyStartFailed(shareId, "Turn on Location in Android settings to share live location.");
            haltAndStopSelf();
            return START_NOT_STICKY;
        }

        scheduleExpiryTimer(shareId, expiresMs);
        notifyStartSucceeded(shareId);
        return START_NOT_STICKY;
    }

    @Nullable
    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    @Override
    public void onDestroy() {
        stopLocationUpdates();
        cancelExpiryTimer();
        activeShareId = null;
        io.shutdown();
        super.onDestroy();
    }

    @Override
    public void onLocationChanged(@NonNull Location location) {
        final String shareId = activeShareId;
        if (shareId == null || shareId.isEmpty()) {
            haltAndStopSelf();
            return;
        }
        long now = System.currentTimeMillis();
        if (HouseLocationPolicy.isExpiredAt(expiresAtEpochMs, now)) {
            haltAndStopSelf();
            return;
        }
        if (!HouseLocationPolicy.shouldUploadFix(lastUploadEpochMs, now, HouseLocationPolicy.LIVE_UPDATE_MIN_INTERVAL_MS)) {
            return;
        }
        lastUploadEpochMs = now;

        final double lat = location.getLatitude();
        final double lng = location.getLongitude();
        final Double accuracy = location.hasAccuracy() ? (double) location.getAccuracy() : null;
        final long capturedMs = location.getTime() > 0L ? location.getTime() : now;
        final String capturedIso = HouseLocationPolicy.formatIsoUtc(capturedMs);

        io.execute(() -> {
            if (!shareId.equals(activeShareId) || client == null) return;
            CompanionSocketClient.LocationResult res = client.updateLiveLocation(shareId, lat, lng, accuracy, capturedIso);
            if (HouseLocationPolicy.shouldHaltOnHttpStatus(res.statusCode)) {
                mainHandler.post(() -> {
                    if (shareId.equals(activeShareId)) {
                        haltAndStopSelf();
                    }
                });
            }
        });
    }

    @Override
    public void onProviderDisabled(@NonNull String provider) {}

    @Override
    public void onProviderEnabled(@NonNull String provider) {}

    @Deprecated
    @Override
    public void onStatusChanged(String provider, int status, Bundle extras) {}

    private boolean hasLocationPermission() {
        return ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
            || ContextCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED;
    }

    private boolean beginLocationUpdates() {
        stopLocationUpdates();
        if (locationManager == null || !hasLocationPermission()) return false;

        boolean registered = false;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
                && locationManager.getAllProviders().contains(LocationManager.FUSED_PROVIDER)) {
            try {
                locationManager.requestLocationUpdates(
                    LocationManager.FUSED_PROVIDER,
                    HouseLocationPolicy.LIVE_REQUEST_INTERVAL_MS,
                    HouseLocationPolicy.LIVE_MIN_DISTANCE_METERS,
                    this,
                    Looper.getMainLooper()
                );
                registered = true;
            } catch (SecurityException | IllegalArgumentException ignored) {}
        }

        if (!registered) {
            for (String provider : new String[] { LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER }) {
                try {
                    if (locationManager.isProviderEnabled(provider)) {
                        locationManager.requestLocationUpdates(
                            provider,
                            HouseLocationPolicy.LIVE_REQUEST_INTERVAL_MS,
                            HouseLocationPolicy.LIVE_MIN_DISTANCE_METERS,
                            this,
                            Looper.getMainLooper()
                        );
                        registered = true;
                    }
                } catch (SecurityException | IllegalArgumentException ignored) {}
            }
        }

        if (!registered) {
            Log.w(TAG, "No location provider available for live updates");
        }
        return registered;
    }

    private void stopLocationUpdates() {
        if (locationManager != null) {
            try {
                locationManager.removeUpdates(this);
            } catch (Exception ignored) {}
        }
    }

    private void scheduleExpiryTimer(String shareId, long expiresMs) {
        cancelExpiryTimer();
        if (expiresMs <= 0L) return;
        long delayMs = Math.max(0L, expiresMs - System.currentTimeMillis());
        expiryRunnable = () -> {
            if (shareId.equals(activeShareId)) {
                haltAndStopSelf();
            }
        };
        mainHandler.postDelayed(expiryRunnable, delayMs);
    }

    private void cancelExpiryTimer() {
        if (expiryRunnable != null) {
            mainHandler.removeCallbacks(expiryRunnable);
            expiryRunnable = null;
        }
    }

    private void haltAndStopSelf() {
        stopLocationUpdates();
        cancelExpiryTimer();
        activeShareId = null;
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    private Notification buildNotification(String shareId, long expiresMs) {
        Intent openIntent = new Intent(this, MainActivity.class);
        openIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent openPending = PendingIntent.getActivity(
            this, 0, openIntent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE
        );

        Intent stopIntent = new Intent(this, HouseLocationService.class);
        stopIntent.setAction(ACTION_STOP_FROM_NOTIFICATION);
        stopIntent.setData(Uri.parse("house-location-stop://share/" + Uri.encode(shareId)));
        stopIntent.putExtra(EXTRA_SHARE_ID, shareId);
        PendingIntent stopPending = PendingIntent.getService(
            this, shareId.hashCode(), stopIntent, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE
        );

        String text = expiresMs > 0L
            ? "Active until " + DateFormat.getTimeFormat(this).format(new Date(expiresMs))
            : "Active until turned off";

        return new NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Sharing live location")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(openPending)
            .addAction(0, "Stop sharing", stopPending)
            .build();
    }

    private static void showOfflineStopPendingNotification(Context context) {
        if (context == null || !canShowLiveNotification(context)) return;
        Notification notice = new NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Live location stopped on this phone")
            .setContentText("Offline — the last fix on the server will clear when back online.")
            .setAutoCancel(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build();
        NotificationManager nm = (NotificationManager) context.getSystemService(Context.NOTIFICATION_SERVICE);
        if (nm != null) {
            nm.notify(PENDING_STOP_NOTIFICATION_ID, notice);
        }
    }
}
