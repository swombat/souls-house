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
}
