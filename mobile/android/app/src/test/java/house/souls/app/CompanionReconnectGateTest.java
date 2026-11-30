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

        Object ws = new Object();
        assertTrue(gate.onSocketOpened(gen, ws));
        assertTrue(gate.onReady(ws));
        assertEquals(2L, gate.nextRetryDelaySeconds(gen));
    }

    @Test
    public void oldSocketCloseAfterNewSocketReadyDoesNotClearConnectedState() {
        CompanionReconnectGate gate = new CompanionReconnectGate();
        Object ws1 = new Object();
        Object ws2 = new Object();

        long gen1 = gate.requestForegroundConnect();
        assertTrue(gate.onSocketOpened(gen1, ws1));
        assertTrue(gate.onReady(ws1));
        assertTrue(gate.isConnected());

        // Background disconnect, then foreground reconnect opens ws2 and reaches ready.
        assertTrue(gate.requestDisconnect());
        assertFalse(gate.isConnected());
        long gen2 = gate.requestForegroundConnect();
        assertTrue(gate.onSocketOpened(gen2, ws2));
        assertTrue(gate.onReady(ws2));
        assertTrue(gate.isConnected());

        // Late close/failure callback from old ws1 must be ignored completely.
        CompanionReconnectGate.SocketCloseResult staleClose = gate.onSocketClosed(ws1);
        assertFalse(staleClose.wasCurrent);
        assertFalse(staleClose.wasConnected);
        assertFalse(staleClose.shouldScheduleReconnect);
        assertTrue(gate.isConnected());
        assertTrue(gate.isCurrentSocket(ws2));
        assertFalse(gate.isCurrentSocket(ws1));

        // Current ws2 close transitions connected -> false and schedules reconnect for gen2.
        CompanionReconnectGate.SocketCloseResult currentClose = gate.onSocketClosed(ws2);
        assertTrue(currentClose.wasCurrent);
        assertTrue(currentClose.wasConnected);
        assertTrue(currentClose.shouldScheduleReconnect);
        assertEquals(gen2, currentClose.failedGeneration);
        assertFalse(gate.isConnected());
    }

    @Test
    public void disconnectInterveningBeforeReadySuppressesConnectedTransition() {
        CompanionReconnectGate gate = new CompanionReconnectGate();
        Object ws1 = new Object();

        long gen1 = gate.requestForegroundConnect();
        assertTrue(gate.onSocketOpened(gen1, ws1));
        assertFalse(gate.isConnected());

        // Background disconnect happens before ws1's ready frame is processed.
        assertFalse(gate.requestDisconnect());
        assertFalse(gate.onReady(ws1));
        assertFalse(gate.isConnected());
        assertFalse(gate.isCurrentSocket(ws1));
    }
}
