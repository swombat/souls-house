package house.souls.app;

/**
 * Pure, JVM-testable state machine separating foreground connect intent from
 * queued reconnect retries so a background disconnect can never lose to a
 * pending retry timer.
 */
final class CompanionReconnectGate {
    static final long[] BACKOFF_SECONDS = new long[] { 2L, 4L, 8L, 15L, 30L };

    private boolean wantConnected = false;
    private long generation = 0L;
    private int attempt = 0;

    synchronized long requestForegroundConnect() {
        wantConnected = true;
        generation += 1L;
        attempt = 0;
        return generation;
    }

    synchronized long requestDisconnect() {
        wantConnected = false;
        generation += 1L;
        attempt = 0;
        return generation;
    }

    synchronized boolean canStartRetry(long expectedGeneration) {
        return wantConnected && generation == expectedGeneration;
    }

    synchronized boolean isActiveGeneration(long expectedGeneration) {
        return wantConnected && generation == expectedGeneration;
    }

    synchronized boolean isWantConnected() {
        return wantConnected;
    }

    synchronized long currentGeneration() {
        return generation;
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

    synchronized void markConnected(long expectedGeneration) {
        if (generation == expectedGeneration) {
            attempt = 0;
        }
    }
}
