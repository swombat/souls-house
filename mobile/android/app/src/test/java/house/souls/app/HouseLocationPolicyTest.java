package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class HouseLocationPolicyTest {
    @Test
    public void shouldStopForEvent_ignoresDelayedStopForPriorShare() {
        assertFalse(HouseLocationPolicy.shouldStopForEvent("share-new", "share-old"));
        assertTrue(HouseLocationPolicy.shouldStopForEvent("share-new", "share-new"));
        assertTrue(HouseLocationPolicy.shouldStopForEvent("share-new", ""));
        assertTrue(HouseLocationPolicy.shouldStopForEvent("share-new", null));
        assertFalse(HouseLocationPolicy.shouldStopForEvent(null, "share-new"));
        assertFalse(HouseLocationPolicy.shouldStopForEvent("", ""));
    }

    @Test
    public void shouldHaltOnHttpStatus_failsClosedOnServerRefusals() {
        assertTrue(HouseLocationPolicy.shouldHaltOnHttpStatus(409));
        assertTrue(HouseLocationPolicy.shouldHaltOnHttpStatus(401));
        assertTrue(HouseLocationPolicy.shouldHaltOnHttpStatus(403));
        assertTrue(HouseLocationPolicy.shouldHaltOnHttpStatus(423));
        assertFalse(HouseLocationPolicy.shouldHaltOnHttpStatus(200));
        assertFalse(HouseLocationPolicy.shouldHaltOnHttpStatus(500));
        assertFalse(HouseLocationPolicy.shouldHaltOnHttpStatus(0));
    }

    @Test
    public void isExpiredAt_checksPositiveDeadlinesOnly() {
        assertFalse(HouseLocationPolicy.isExpiredAt(0L, 1_000_000L));
        assertFalse(HouseLocationPolicy.isExpiredAt(2_000L, 1_999L));
        assertTrue(HouseLocationPolicy.isExpiredAt(2_000L, 2_000L));
        assertTrue(HouseLocationPolicy.isExpiredAt(2_000L, 2_500L));
    }

    @Test
    public void shouldUploadFix_throttlesBetweenFixes() {
        assertTrue(HouseLocationPolicy.shouldUploadFix(0L, 10_000L, 30_000L));
        assertFalse(HouseLocationPolicy.shouldUploadFix(10_000L, 39_999L, 30_000L));
        assertTrue(HouseLocationPolicy.shouldUploadFix(10_000L, 40_000L, 30_000L));
    }

    @Test
    public void isValidDuration_acceptsOnlySupportedOptions() {
        assertTrue(HouseLocationPolicy.isValidDuration("1h"));
        assertTrue(HouseLocationPolicy.isValidDuration("4h"));
        assertTrue(HouseLocationPolicy.isValidDuration("until_stopped"));
        assertFalse(HouseLocationPolicy.isValidDuration("24h"));
        assertFalse(HouseLocationPolicy.isValidDuration(""));
        assertFalse(HouseLocationPolicy.isValidDuration(null));
    }

    @Test
    public void parseIsoEpochMs_handlesIsoTimestamps() {
        long ms = HouseLocationPolicy.parseIsoEpochMs("2026-11-30T13:30:00.000Z");
        assertTrue(ms > 0L);
        assertEquals("2026-11-30T13:30:00Z", HouseLocationPolicy.formatIsoUtc(ms));
        assertEquals(0L, HouseLocationPolicy.parseIsoEpochMs(""));
        assertEquals(0L, HouseLocationPolicy.parseIsoEpochMs(null));
        assertEquals(0L, HouseLocationPolicy.parseIsoEpochMs("not-a-date"));
    }

    @Test
    public void canShowLiveNotification_requiresPermissionAppToggleAndChannel() {
        assertTrue(HouseLocationPolicy.canShowLiveNotification(true, true, true));
        assertFalse(HouseLocationPolicy.canShowLiveNotification(false, true, true));
        assertFalse(HouseLocationPolicy.canShowLiveNotification(true, false, true));
        assertFalse(HouseLocationPolicy.canShowLiveNotification(true, true, false));
    }

    @Test
    public void shouldAcceptStartCompletion_rejectsStaleGenerationAfterStopOrSignOut() {
        assertTrue(HouseLocationPolicy.shouldAcceptStartCompletion(3L, 3L));
        assertFalse(HouseLocationPolicy.shouldAcceptStartCompletion(3L, 4L));
    }

    @Test
    public void shouldInvalidateLifecycle_doesNotCancelInFlightStartForDelayedPriorShareStop() {
        // Delayed Stop for share A while Start for share B is in flight (no active share yet).
        assertFalse(HouseLocationPolicy.shouldInvalidateLifecycle(null, "share-A"));
        assertFalse(HouseLocationPolicy.shouldInvalidateLifecycle("", "share-A"));
        // Delayed Stop for share A after share B is installed locally.
        assertFalse(HouseLocationPolicy.shouldInvalidateLifecycle("share-B", "share-A"));
        // Matching Stop for active share A invalidates.
        assertTrue(HouseLocationPolicy.shouldInvalidateLifecycle("share-A", "share-A"));
        // Unconditional / unscoped Stop (sign-out, pause, revoke, empty shareId) always invalidates.
        assertTrue(HouseLocationPolicy.shouldInvalidateLifecycle(null, null));
        assertTrue(HouseLocationPolicy.shouldInvalidateLifecycle(null, ""));
        assertTrue(HouseLocationPolicy.shouldInvalidateLifecycle("share-B", null));
    }

    @Test
    public void shouldClearPendingStop_clearsOnSuccessOrAlreadyGoneAndKeepsOnOfflineError() {
        assertTrue(HouseLocationPolicy.shouldClearPendingStop(true, 200));
        assertTrue(HouseLocationPolicy.shouldClearPendingStop(false, 409));
        assertTrue(HouseLocationPolicy.shouldClearPendingStop(false, 404));
        assertFalse(HouseLocationPolicy.shouldClearPendingStop(false, 0));
        assertFalse(HouseLocationPolicy.shouldClearPendingStop(false, 503));
    }
}
