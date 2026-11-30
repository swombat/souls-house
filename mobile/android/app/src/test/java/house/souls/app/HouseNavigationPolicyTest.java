package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertTrue;

import org.junit.Test;

public class HouseNavigationPolicyTest {
    private static final String ORIGIN = "https://souls.house";

    @Test
    public void persistsAllowlistedInAppDestinationsAndSafeQueryParamsOnly() {
        assertEquals(
            "/accounts/abc/chats/eVwpdj?tab=messages",
            HouseNavigationPolicy.normalizePersistablePath(
                "https://souls.house/accounts/abc/chats/eVwpdj?tab=messages#latest",
                ORIGIN,
                true
            )
        );
        assertEquals(
            "/accounts/abc/chats/eVwpdj?room=main",
            HouseNavigationPolicy.normalizePersistablePath(
                "https://souls.house/accounts/abc/chats/eVwpdj?room=main&token=secret123&code=oauth_xyz",
                ORIGIN,
                true
            )
        );
        assertEquals(
            "/accounts/abc/computers",
            HouseNavigationPolicy.normalizePersistablePath(
                "https://souls.house/accounts/abc/computers/",
                ORIGIN,
                true
            )
        );
        assertEquals(
            "/accounts/abc/field?tab=songs&item=song-42",
            HouseNavigationPolicy.normalizePersistablePath(
                "https://souls.house/accounts/abc/field?tab=songs&item=song-42&sig=bad",
                ORIGIN,
                true
            )
        );
        assertEquals(
            "https://souls.house/accounts/abc/chats/eVwpdj?tab=messages",
            HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "/accounts/abc/chats/eVwpdj?tab=messages", true)
        );
    }

    @Test
    public void rejectsAuthCallbackOneShotAndUnknownRoutes() {
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/email-confirmation?token=abc", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/signup", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/check-email", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/set-password?token=abc", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/api_keys/approvals/tok_123", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/accounts/abc/service_connections/1/pairing/link?code=xyz", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/accounts/abc/billing/trial_return?session_id=cs_1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/accounts/abc/invitations/accept", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/attachment_previews/signed123/photo.jpg", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/session/new", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/login", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/logout", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/sign_out", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/passwords/new", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/offline.html", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/unknown/route", ORIGIN, true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "/email-confirmation?token=abc", true));
    }

    @Test
    public void choosesRestoreActionAcrossColdStartRecentsAndDeepLinks() {
        // Cold launch or Recents recreation where WebView history was not restored -> load saved chat.
        HouseNavigationPolicy.RestoreDecision recentsFallback = HouseNavigationPolicy.chooseRestoreAction(
            false,
            false,
            ORIGIN,
            "/accounts/abc/chats/eVwpdj",
            true
        );
        assertEquals(HouseNavigationPolicy.RestoreAction.LOAD_SAVED_URL, recentsFallback.action);
        assertEquals("https://souls.house/accounts/abc/chats/eVwpdj", recentsFallback.url);

        // Recents recreation where WebView.restoreState restored history -> keep WebView history.
        HouseNavigationPolicy.RestoreDecision restoredHistory = HouseNavigationPolicy.chooseRestoreAction(
            false,
            true,
            ORIGIN,
            "/accounts/abc/chats/eVwpdj",
            true
        );
        assertEquals(HouseNavigationPolicy.RestoreAction.KEEP_WEBVIEW_STATE, restoredHistory.action);
        assertNull(restoredHistory.url);

        // Deep link always takes priority over saved route and WebView history.
        HouseNavigationPolicy.RestoreDecision deepLink = HouseNavigationPolicy.chooseRestoreAction(
            true,
            false,
            ORIGIN,
            "/accounts/abc/chats/eVwpdj",
            true
        );
        assertEquals(HouseNavigationPolicy.RestoreAction.NONE, deepLink.action);
        assertNull(deepLink.url);

        // WebView state preservation allows home and allowlisted destinations, never one-shot/auth URLs.
        assertTrue(HouseNavigationPolicy.isSafeToPreserveWebViewState("https://souls.house/", ORIGIN, true));
        assertTrue(HouseNavigationPolicy.isSafeToPreserveWebViewState("https://souls.house/accounts/abc/chats/eVwpdj", ORIGIN, true));
        assertFalse(HouseNavigationPolicy.isSafeToPreserveWebViewState("https://souls.house/email-confirmation?token=abc", ORIGIN, true));
        assertFalse(HouseNavigationPolicy.isSafeToPreserveWebViewState("https://souls.house/login", ORIGIN, true));
    }

    @Test
    public void rejectsCrossOriginAndProtocolRelativeValues() {
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://evil.example/accounts/1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("http://souls.house/accounts/1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "//evil.example/phish", true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "/session", true));
    }
}
