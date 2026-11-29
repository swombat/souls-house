package house.souls.app;

import static org.junit.Assert.*;

import org.junit.Test;

public class HousePhoneGuardTest {
    private static final String CONFIGURED = "https://example.test";

    @Test
    public void originChecksSchemeHostAndEffectivePort() {
        assertTrue(HousePhoneGuard.isAllowedDocumentUrl("https://example.test/chats/1", CONFIGURED, true));
        assertTrue(HousePhoneGuard.isAllowedDocumentUrl("https://example.test:443/chats/1", CONFIGURED, true));
        assertEquals("https://example.test", HousePhoneGuard.configuredNormalizedOrigin("https://example.test:443/foo", true));

        // Scheme mismatch / HTTP downgrade rejected in release and when configured is HTTPS.
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("http://example.test/chats/1", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("http://example.test/chats/1", CONFIGURED, false));
        assertNull(HousePhoneGuard.configuredNormalizedOrigin("http://example.test", true));

        // Effective port mismatch rejected.
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("https://example.test:8443/chats/1", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("https://example.test:443/chats/1", "https://example.test:8443", true));
        assertTrue(HousePhoneGuard.isAllowedDocumentUrl("https://example.test:8443/chats/1", "https://example.test:8443", true));

        // Host / subdomain / non-web schemes rejected.
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("https://stone.example.test/", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("https://example.test.evil.com/", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("capacitor://localhost/", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("file:///android_asset/offline.html", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedDocumentUrl("about:blank", CONFIGURED, true));
    }

    @Test
    public void captureBelongsToInitiatingRequestAcrossCancelReplacementAndExpiry() {
        HousePhoneGuard.PromptCoordinator coord = new HousePhoneGuard.PromptCoordinator();
        long now = 1_700_000_000_000L;
        CompanionSocketClient.PhotoRequestPrompt req1 =
            new CompanionSocketClient.PhotoRequestPrompt("req-1", "Mira", "Workshop", "Show board", now + 60_000L);
        CompanionSocketClient.PhotoRequestPrompt req2 =
            new CompanionSocketClient.PhotoRequestPrompt("req-2", "Lume", "Studio", "Show desk", now + 60_000L);

        // Happy path: capture + valid preview allows Send; preview decode failure blocks Send.
        coord.activate(req1);
        HousePhoneGuard.CaptureSession s1 = coord.beginCapture("req-1", now);
        assertNotNull(s1);
        assertEquals("req-1", coord.validateSession(s1, now + 1_000L).requestId);
        assertFalse("preview decode failure must block Send", coord.canSend(s1, false, now + 1_000L));
        assertTrue(coord.canSend(s1, true, now + 1_000L));

        // Cancel during capture discards stale session.
        assertTrue(coord.cancel("req-1"));
        assertNull(coord.validateSession(s1, now + 2_000L));
        assertFalse(coord.canSend(s1, true, now + 2_000L));

        // Replacement during capture discards stale session AND preserves newer prompt.
        coord.activate(req1);
        HousePhoneGuard.CaptureSession stale = coord.beginCapture("req-1", now);
        assertNotNull(stale);
        coord.activate(req2);
        assertNull("stale capture must not bind to replacement request", coord.validateSession(stale, now + 1_000L));
        assertFalse("stale completion must not clear newer prompt", coord.clearIfMatches(stale.requestId, stale.token));
        assertEquals("req-2", coord.getActivePrompt().requestId);

        // Expiry during capture discards result.
        HousePhoneGuard.CaptureSession s2 = coord.beginCapture("req-2", now + 1_000L);
        assertNotNull(s2);
        assertNull("expired request must be rejected", coord.validateSession(s2, now + 61_000L));
        assertFalse(coord.canSend(s2, true, now + 61_000L));
    }

    @Test
    public void ingressRequiresMainFrameExactOriginAndVerifiedBridge() {
        // Legacy bridge or missing WEB_MESSAGE_LISTENER keeps HousePhone unavailable.
        assertFalse(HousePhoneGuard.shouldInstallIngress(false, false, CONFIGURED, true));
        assertFalse(HousePhoneGuard.shouldInstallIngress(true, true, CONFIGURED, true));
        assertFalse(HousePhoneGuard.shouldInstallIngress(true, false, "http://example.test", true));
        assertTrue(HousePhoneGuard.shouldInstallIngress(true, false, CONFIGURED, true));

        // Subframe (iframe) is rejected at native ingress even when on the exact trusted origin.
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(false, "https://example.test", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(false, "https://example.test:443", CONFIGURED, true));

        // Main frame with wrong caller origin (scheme, port, host, capacitor://, null) is rejected.
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(true, "http://example.test", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(true, "https://example.test:8443", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(true, "https://stone.example.test", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(true, "capacitor://localhost", CONFIGURED, true));
        assertFalse(HousePhoneGuard.isAllowedIngressCaller(true, null, CONFIGURED, true));

        // Only the configured top frame is allowed at native ingress.
        assertTrue(HousePhoneGuard.isAllowedIngressCaller(true, "https://example.test", CONFIGURED, true));
        assertTrue(HousePhoneGuard.isAllowedIngressCaller(true, "https://example.test:443", CONFIGURED, true));
    }
}
