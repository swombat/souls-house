package house.souls.app;

import java.net.URI;

/**
 * Pure, JVM-testable security and capture-session invariants for HousePhonePlugin:
 * - Full origin verification (scheme, host, effective port; HTTPS required in release).
 * - Request-bound capture session tracking so cancel, replacement, or expiry during
 *   camera permission/capture discards stale results without touching newer UI.
 */
final class HousePhoneGuard {
    private HousePhoneGuard() {}

    static final class Origin {
        final String scheme;
        final String host;
        final int effectivePort;
        final String normalized;

        Origin(String scheme, String host, int effectivePort, String normalized) {
            this.scheme = scheme;
            this.host = host;
            this.effectivePort = effectivePort;
            this.normalized = normalized;
        }
    }

    static Origin parseOrigin(String rawUrl, boolean requireHttps) {
        if (rawUrl == null || rawUrl.trim().isEmpty()) return null;
        try {
            URI uri = URI.create(rawUrl.trim());
            String scheme = uri.getScheme();
            String host = uri.getHost();
            if (scheme == null || host == null || host.isEmpty()) return null;
            if (uri.getRawUserInfo() != null) return null;

            String lowerScheme = scheme.toLowerCase(java.util.Locale.ROOT);
            if (requireHttps) {
                if (!"https".equals(lowerScheme)) return null;
            } else {
                if (!"https".equals(lowerScheme) && !"http".equals(lowerScheme)) return null;
            }

            int port = uri.getPort();
            int defaultPort = "https".equals(lowerScheme) ? 443 : 80;
            int effectivePort = port == -1 ? defaultPort : port;
            if (effectivePort <= 0 || effectivePort > 65535) return null;

            String lowerHost = host.toLowerCase(java.util.Locale.ROOT);
            String normalized = effectivePort == defaultPort
                ? lowerScheme + "://" + lowerHost
                : lowerScheme + "://" + lowerHost + ":" + effectivePort;
            return new Origin(lowerScheme, lowerHost, effectivePort, normalized);
        } catch (Exception e) {
            return null;
        }
    }

    static boolean isAllowedDocumentUrl(String currentUrl, String configuredUrl, boolean requireHttps) {
        Origin allowed = parseOrigin(configuredUrl, requireHttps);
        if (allowed == null) return false;
        Origin current = parseOrigin(currentUrl, requireHttps);
        if (current == null) return false;
        return allowed.scheme.equals(current.scheme)
            && allowed.host.equals(current.host)
            && allowed.effectivePort == current.effectivePort;
    }

    static String configuredNormalizedOrigin(String configuredUrl, boolean requireHttps) {
        Origin allowed = parseOrigin(configuredUrl, requireHttps);
        return allowed != null ? allowed.normalized : null;
    }

    /**
     * HousePhone ingress is installed ONLY when AndroidX WebMessageListener is supported,
     * Capacitor is not using the unverified legacy JavascriptInterface bridge, and the
     * native server.url parses to a valid origin (HTTPS mandatory in release builds).
     */
    static boolean shouldInstallIngress(
        boolean webMessageListenerSupported,
        boolean usingLegacyBridge,
        String configuredUrl,
        boolean requireHttps
    ) {
        if (!webMessageListenerSupported || usingLegacyBridge) return false;
        return parseOrigin(configuredUrl, requireHttps) != null;
    }

    /**
     * Enforces the trusted top-frame boundary at native message ingress using the
     * caller frame provenance supplied by Chromium (isMainFrame + sourceOrigin),
     * not merely the WebView's current top-level URL.
     */
    static boolean isAllowedIngressCaller(
        boolean isMainFrame,
        String sourceOrigin,
        String configuredUrl,
        boolean requireHttps
    ) {
        if (!isMainFrame) return false;
        return isAllowedDocumentUrl(sourceOrigin, configuredUrl, requireHttps);
    }

    static final class CaptureSession {
        final String requestId;
        final long token;

        CaptureSession(String requestId, long token) {
            this.requestId = requestId;
            this.token = token;
        }
    }

    static final class PromptCoordinator {
        private CompanionSocketClient.PhotoRequestPrompt activePrompt;
        private long activeToken = 0;

        synchronized boolean isSameActivePrompt(String requestId) {
            return activePrompt != null && activePrompt.requestId.equals(requestId);
        }

        synchronized CompanionSocketClient.PhotoRequestPrompt getActivePrompt() {
            return activePrompt;
        }

        synchronized long activate(CompanionSocketClient.PhotoRequestPrompt prompt) {
            activePrompt = prompt;
            activeToken += 1;
            return activeToken;
        }

        synchronized boolean cancel(String requestId) {
            if (activePrompt == null) return false;
            if (requestId == null || requestId.isEmpty() || activePrompt.requestId.equals(requestId)) {
                activePrompt = null;
                activeToken += 1;
                return true;
            }
            return false;
        }

        synchronized void clearAll() {
            activePrompt = null;
            activeToken += 1;
        }

        synchronized CaptureSession beginCapture(String requestId, long nowMs) {
            if (activePrompt == null || !activePrompt.requestId.equals(requestId)) return null;
            if (activePrompt.isExpiredAt(nowMs)) {
                activePrompt = null;
                activeToken += 1;
                return null;
            }
            activeToken += 1;
            return new CaptureSession(requestId, activeToken);
        }

        synchronized CompanionSocketClient.PhotoRequestPrompt validateSession(CaptureSession session, long nowMs) {
            if (session == null || activePrompt == null) return null;
            if (activeToken != session.token || !activePrompt.requestId.equals(session.requestId)) return null;
            if (activePrompt.isExpiredAt(nowMs)) {
                activePrompt = null;
                activeToken += 1;
                return null;
            }
            return activePrompt;
        }

        synchronized boolean canSend(CaptureSession session, boolean previewDecoded, long nowMs) {
            if (!previewDecoded) return false;
            return validateSession(session, nowMs) != null;
        }

        synchronized boolean clearIfMatches(String requestId, long token) {
            if (activePrompt != null && activePrompt.requestId.equals(requestId) && activeToken == token) {
                activePrompt = null;
                activeToken += 1;
                return true;
            }
            return false;
        }
    }
}
