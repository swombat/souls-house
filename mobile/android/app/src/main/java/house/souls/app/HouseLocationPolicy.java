package house.souls.app;

import java.time.Instant;
import java.util.Iterator;
import java.util.LinkedHashSet;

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

    /**
     * Thread-safe lifecycle tracker used directly by HousePhonePlugin:
     * - `generation` advances ONLY on unconditional invalidation (sign-out, pause, revoke, unscoped Stop).
     * - Share-scoped Stops never advance `generation`, so stopping still-local A never cancels in-flight B.
     * - Share-scoped Stops are remembered in `stoppedShareIds` so a Stop for B that arrives before B's
     *   Start HTTP response still rejects B when the response lands.
     */
    static final class Lifecycle {
        private static final int MAX_REMEMBERED_STOPS = 64;

        private long generation = 0L;
        private String activeShareId = null;
        private final LinkedHashSet<String> stoppedShareIds = new LinkedHashSet<>();

        synchronized long beginRequest() {
            return generation;
        }

        synchronized long getGeneration() {
            return generation;
        }

        synchronized String getActiveShareId() {
            return activeShareId;
        }

        synchronized boolean canAcceptStart(long startedGeneration, String shareId) {
            if (shareId == null || shareId.isEmpty()) {
                return false;
            }
            if (!shouldAcceptStartCompletion(startedGeneration, generation)) {
                return false;
            }
            return !stoppedShareIds.contains(shareId);
        }

        synchronized boolean acceptStart(long startedGeneration, String shareId) {
            if (!canAcceptStart(startedGeneration, shareId)) {
                return false;
            }
            activeShareId = shareId;
            return true;
        }

        synchronized boolean handleStop(String shareId) {
            boolean shouldStop = shouldStopForEvent(activeShareId, shareId);
            if (shareId != null && !shareId.isEmpty()) {
                rememberStopped(shareId);
            } else {
                generation++;
            }
            if (shouldStop) {
                activeShareId = null;
            }
            return shouldStop;
        }

        synchronized void stopUnconditionally() {
            generation++;
            activeShareId = null;
        }

        private void rememberStopped(String shareId) {
            if (stoppedShareIds.add(shareId) && stoppedShareIds.size() > MAX_REMEMBERED_STOPS) {
                Iterator<String> it = stoppedShareIds.iterator();
                if (it.hasNext()) {
                    it.next();
                    it.remove();
                }
            }
        }
    }

    /**
     * Coordinates the race between the Android foreground service start callback
     * and the startup timeout so a late onStarted() after timeout immediately
     * stops its own share instead of leaving tracking running.
     */
    static final class StartHandoff {
        enum Outcome {
            ACCEPTED,
            STOP_LATE_SERVICE,
            IGNORED
        }

        private boolean settled = false;
        private boolean timedOut = false;

        synchronized boolean onTimeout() {
            if (settled) {
                return false;
            }
            settled = true;
            timedOut = true;
            return true;
        }

        synchronized Outcome onServiceStarted() {
            if (!settled) {
                settled = true;
                return Outcome.ACCEPTED;
            }
            return timedOut ? Outcome.STOP_LATE_SERVICE : Outcome.IGNORED;
        }

        synchronized boolean onServiceFailed() {
            if (settled) {
                return false;
            }
            settled = true;
            return true;
        }
    }
}
