package house.souls.app;

import java.time.Instant;

/**
 * Pure-Java policy helpers for native phone location sharing.
 * Kept free of Android framework dependencies so JUnit tests exercise
 * share_id binding, fail-closed status handling, expiry, and upload throttling.
 */
final class HouseLocationPolicy {
    static final long LIVE_UPDATE_MIN_INTERVAL_MS = 30_000L;
    static final long LIVE_REQUEST_INTERVAL_MS = 60_000L;
    static final float LIVE_MIN_DISTANCE_METERS = 0.0f;

    private HouseLocationPolicy() {}

    static boolean isValidDuration(String duration) {
        return "1h".equals(duration) || "4h".equals(duration) || "until_stopped".equals(duration);
    }

    static boolean canShowLiveNotification(
        boolean runtimePermissionGranted,
        boolean appNotificationsEnabled,
        boolean channelEnabled
    ) {
        return runtimePermissionGranted && appNotificationsEnabled && channelEnabled;
    }

    static boolean shouldAcceptStartCompletion(long startedGeneration, long currentGeneration) {
        return startedGeneration == currentGeneration;
    }

    /**
     * Returns true when a stop signal should advance lifecycleGeneration (invalidating
     * any in-flight permission prompt or Start HTTP completion).
     * - Empty/null eventShareId is an unconditional stop (sign-out, pause, revoke, unscoped stop)
     *   and always invalidates in-flight Starts.
     * - Non-empty eventShareId invalidates ONLY when it matches activeShareId, so a delayed
     *   Stop for share A cannot cancel an in-flight Start for share B.
     */
    static boolean shouldInvalidateLifecycle(String activeShareId, String eventShareId) {
        if (eventShareId == null || eventShareId.isEmpty()) {
            return true;
        }
        return eventShareId.equals(activeShareId);
    }

    static boolean shouldClearPendingStop(boolean ok, int statusCode) {
        return ok || statusCode == 404 || statusCode == 409;
    }

    /**
     * Returns true when a stop signal should halt the active live share.
     * - Empty/null eventShareId is an unconditional stop (sign-out, revoke, pause).
     * - Non-empty eventShareId stops ONLY when it matches activeShareId, so delayed
     *   stop broadcasts or callbacks for an older share cannot stop a newer share.
     */
    static boolean shouldStopForEvent(String activeShareId, String eventShareId) {
        if (activeShareId == null || activeShareId.isEmpty()) {
            return false;
        }
        if (eventShareId == null || eventShareId.isEmpty()) {
            return true;
        }
        return activeShareId.equals(eventShareId);
    }

    /**
     * Fail closed on server refusals: 409 (not_sharing / expired / superseded),
     * 401 (revoked), 403 (capability unavailable), 423 (paused).
     */
    static boolean shouldHaltOnHttpStatus(int statusCode) {
        return statusCode == 401 || statusCode == 403 || statusCode == 409 || statusCode == 423;
    }

    static boolean isExpiredAt(long expiresAtEpochMs, long nowEpochMs) {
        return expiresAtEpochMs > 0L && nowEpochMs >= expiresAtEpochMs;
    }

    static boolean shouldUploadFix(long lastUploadEpochMs, long nowEpochMs, long minIntervalMs) {
        return lastUploadEpochMs <= 0L || (nowEpochMs - lastUploadEpochMs) >= minIntervalMs;
    }

    static long parseIsoEpochMs(String iso) {
        if (iso == null || iso.trim().isEmpty()) {
            return 0L;
        }
        try {
            return Instant.parse(iso.trim()).toEpochMilli();
        } catch (Exception ignored) {
            return 0L;
        }
    }

    static String formatIsoUtc(long epochMs) {
        return Instant.ofEpochMilli(epochMs).toString();
    }
}
