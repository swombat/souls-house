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
    public void lifecycle_stopForStillLocalADoesNotInvalidatePendingB() {
        HouseLocationPolicy.Lifecycle lifecycle = new HouseLocationPolicy.Lifecycle();
        long genA = lifecycle.beginRequest();
        assertTrue(lifecycle.acceptStart(genA, "share-A"));

        long genB = lifecycle.beginRequest();
        assertTrue(lifecycle.handleStop("share-A"));
        assertEquals(null, lifecycle.getActiveShareId());
        assertEquals(genB, lifecycle.getGeneration());
        assertTrue(lifecycle.acceptStart(genB, "share-B"));
        assertEquals("share-B", lifecycle.getActiveShareId());

        // Delayed Stop for A after B is installed locally leaves B intact.
        assertFalse(lifecycle.handleStop("share-A"));
        assertEquals("share-B", lifecycle.getActiveShareId());
    }

    @Test
    public void lifecycle_earlyStopForNewShareBeforeStartResponseRejectsB() {
        // Case 1: idle locally when Stop for B arrives ahead of Start response.
        HouseLocationPolicy.Lifecycle idle = new HouseLocationPolicy.Lifecycle();
        long genB = idle.beginRequest();
        assertFalse(idle.handleStop("share-B"));
        assertFalse(idle.canAcceptStart(genB, "share-B"));
        assertFalse(idle.acceptStart(genB, "share-B"));
        assertEquals(null, idle.getActiveShareId());

        // Case 2: share A still active locally when Stop for B arrives ahead of Start response.
        HouseLocationPolicy.Lifecycle active = new HouseLocationPolicy.Lifecycle();
        long genA = active.beginRequest();
        assertTrue(active.acceptStart(genA, "share-A"));
        long genB2 = active.beginRequest();
        assertFalse(active.handleStop("share-B"));
        assertEquals("share-A", active.getActiveShareId());
        assertFalse(active.acceptStart(genB2, "share-B"));
        assertEquals("share-A", active.getActiveShareId());
    }

    @Test
    public void lifecycle_unconditionalAndUnscopedStopsInvalidateInFlightStart() {
        HouseLocationPolicy.Lifecycle signOut = new HouseLocationPolicy.Lifecycle();
        long gen1 = signOut.beginRequest();
        signOut.stopUnconditionally();
        assertFalse(signOut.acceptStart(gen1, "share-1"));

        HouseLocationPolicy.Lifecycle unscoped = new HouseLocationPolicy.Lifecycle();
        long gen2 = unscoped.beginRequest();
        unscoped.handleStop(null);
        assertFalse(unscoped.acceptStart(gen2, "share-2"));
    }

    @Test
    public void startHandoff_timeoutBeforeServiceStartSignalsLateStop() {
        HouseLocationPolicy.Lifecycle lifecycle = new HouseLocationPolicy.Lifecycle();
        long gen = lifecycle.beginRequest();
        HouseLocationPolicy.StartHandoff handoff = new HouseLocationPolicy.StartHandoff();

        // Timeout fires before HouseLocationService starts and reports back.
        assertTrue(handoff.onTimeout());
        lifecycle.handleStop("share-timeout");

        // Late onStarted() must stop that exact service share rather than silently returning.
        assertEquals(HouseLocationPolicy.StartHandoff.Outcome.STOP_LATE_SERVICE, handoff.onServiceStarted());
        assertFalse(lifecycle.acceptStart(gen, "share-timeout"));
    }

    @Test
    public void startHandoff_serviceStartBeforeTimeoutAcceptsAndSuppressesTimeout() {
        HouseLocationPolicy.StartHandoff handoff = new HouseLocationPolicy.StartHandoff();
        assertEquals(HouseLocationPolicy.StartHandoff.Outcome.ACCEPTED, handoff.onServiceStarted());
        assertFalse(handoff.onTimeout());
        assertFalse(handoff.onServiceFailed());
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
