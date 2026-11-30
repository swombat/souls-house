package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class CompanionReconnectGateTest {
    @Test
    public void queuedRetryCannotReopenSocketAfterBackgroundDisconnect() {
        CompanionReconnectGate gate = new CompanionReconnectGate();
        long gen1 = gate.requestForegroundConnect();
        assertEquals(2L, gate.nextRetryDelaySeconds(gen1));

        // App backgrounds and disconnects before the queued retry runs.
        gate.requestDisconnect();

        // Queued retry fires: must be rejected and must NOT restore wantConnected.
        assertFalse(gate.canStartRetry(gen1));
        assertFalse(gate.isActiveGeneration(gen1));
        assertFalse(gate.isWantConnected());
        assertEquals(-1L, gate.nextRetryDelaySeconds(gen1));
    }

    @Test
    public void staleRetryFromEarlierForegroundSessionIsIgnoredAfterReconnect() {
        CompanionReconnectGate gate = new CompanionReconnectGate();
        long gen1 = gate.requestForegroundConnect();
        assertEquals(2L, gate.nextRetryDelaySeconds(gen1));

        // App backgrounds, then foregrounds again cleanly.
        gate.requestDisconnect();
        long gen2 = gate.requestForegroundConnect();

        // Stale retry from gen1 must not run or advance gen2 backoff.
        assertFalse(gate.canStartRetry(gen1));
        assertTrue(gate.canStartRetry(gen2));
        assertEquals(2L, gate.nextRetryDelaySeconds(gen2));
    }

    @Test
    public void normalForegroundRecoveryBacksOffAndResetsOnReady() {
        CompanionReconnectGate gate = new CompanionReconnectGate();
        long gen = gate.requestForegroundConnect();

        assertTrue(gate.canStartRetry(gen));
        assertEquals(2L, gate.nextRetryDelaySeconds(gen));
        assertEquals(4L, gate.nextRetryDelaySeconds(gen));
        assertEquals(8L, gate.nextRetryDelaySeconds(gen));
        assertEquals(15L, gate.nextRetryDelaySeconds(gen));
        assertEquals(30L, gate.nextRetryDelaySeconds(gen));
        assertEquals(30L, gate.nextRetryDelaySeconds(gen));

        gate.markConnected(gen);
        assertEquals(2L, gate.nextRetryDelaySeconds(gen));
    }
}
