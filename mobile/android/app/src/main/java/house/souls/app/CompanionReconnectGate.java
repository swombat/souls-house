package house.souls.app;

/**
 * Pure, JVM-testable state machine separating foreground connect intent from
 * queued reconnect retries and owning current-socket / connected transitions
 * so stale socket callbacks and background disconnects can never corrupt the
 * connected indicator or reopen a socket in the background.
 */
final class CompanionReconnectGate {
    static final long[] BACKOFF_SECONDS = new long[] { 2L, 4L, 8L, 15L, 30L };

    static final class SocketCloseResult {
        static final SocketCloseResult IGNORED = new SocketCloseResult(false, false, false, 0L);

        final boolean wasCurrent;
        final boolean wasConnected;
        final boolean shouldScheduleReconnect;
        final long failedGeneration;

        SocketCloseResult(boolean wasCurrent, boolean wasConnected, boolean shouldScheduleReconnect, long failedGeneration) {
            this.wasCurrent = wasCurrent;
            this.wasConnected = wasConnected;
            this.shouldScheduleReconnect = shouldScheduleReconnect;
            this.failedGeneration = failedGeneration;
        }
    }

    private boolean wantConnected = false;
    private long generation = 0L;
    private int attempt = 0;
    private Object activeSocket = null;
    private long activeSocketGeneration = 0L;
    private boolean connected = false;

    synchronized long requestForegroundConnect() {
        wantConnected = true;
        generation += 1L;
        attempt = 0;
        return generation;
    }

    /**
     * Marks background/manual disconnect and returns whether the indicator was
     * previously connected (so the caller can emit a single false transition).
     */
    synchronized boolean requestDisconnect() {
        wantConnected = false;
        generation += 1L;
        attempt = 0;
        activeSocket = null;
        activeSocketGeneration = 0L;
        boolean wasConnected = connected;
        connected = false;
        return wasConnected;
    }

    synchronized boolean onSocketOpened(long expectedGeneration, Object socketToken) {
        if (socketToken == null || !wantConnected || generation != expectedGeneration || activeSocket != null) {
            return false;
        }
        activeSocket = socketToken;
        activeSocketGeneration = expectedGeneration;
        return true;
    }

    /**
     * Validates that the socket is still current and active, marks the client
     * connected, and returns true if the caller should publish connected=true.
     */
    synchronized boolean onReady(Object socketToken) {
        if (socketToken == null
            || activeSocket != socketToken
            || !wantConnected
            || generation != activeSocketGeneration) {
            return false;
        }
        attempt = 0;
        boolean changed = !connected;
        connected = true;
        return changed;
    }

    synchronized boolean isCurrentSocket(Object socketToken) {
        return socketToken != null && activeSocket == socketToken;
    }

    synchronized SocketCloseResult onSocketClosed(Object socketToken) {
        if (socketToken == null || activeSocket != socketToken) {
            return SocketCloseResult.IGNORED;
        }
        long failedGeneration = activeSocketGeneration;
        activeSocket = null;
        activeSocketGeneration = 0L;
        boolean wasConnected = connected;
        connected = false;
        boolean shouldReconnect = wantConnected && generation == failedGeneration;
        return new SocketCloseResult(true, wasConnected, shouldReconnect, failedGeneration);
    }

    synchronized boolean canStartRetry(long expectedGeneration) {
        return wantConnected && generation == expectedGeneration && activeSocket == null;
    }

    synchronized boolean isActiveGeneration(long expectedGeneration) {
        return wantConnected && generation == expectedGeneration;
    }

    synchronized boolean isWantConnected() {
        return wantConnected;
    }

    synchronized boolean isConnected() {
        return connected;
    }

    synchronized long nextRetryDelaySeconds(long expectedGeneration) {
        if (!wantConnected || generation != expectedGeneration) {
            return -1L;
        }
        int idx = Math.min(attempt, BACKOFF_SECONDS.length - 1);
        long delay = BACKOFF_SECONDS[idx];
        attempt = Math.min(attempt + 1, BACKOFF_SECONDS.length);
        return delay;
    }
}
