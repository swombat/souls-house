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
    public void choosesSanitizedRestoreUrlForColdStartAndRecentsWhileKeepingDeepLinkPriority() {
        // Cold launch and Recents recreation both restore only the sanitized last page.
        assertEquals(
            "https://souls.house/accounts/abc/chats/eVwpdj?room=main",
            HouseNavigationPolicy.chooseRestoreUrl(
                false,
                ORIGIN,
                "/accounts/abc/chats/eVwpdj?room=main&token=dummy_excluded",
                true
            )
        );

        // Deep link always takes priority over saved route.
        assertNull(HouseNavigationPolicy.chooseRestoreUrl(
            true,
            ORIGIN,
            "/accounts/abc/chats/eVwpdj",
            true
        ));

        // Excluded one-shot/auth paths are never restored even if tampered in prefs.
        assertNull(HouseNavigationPolicy.chooseRestoreUrl(
            false,
            ORIGIN,
            "/email-confirmation?token=dummy_excluded",
            true
        ));
    }

    @Test
    public void rejectsCrossOriginAndProtocolRelativeValues() {
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://evil.example/accounts/1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("http://souls.house/accounts/1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "//evil.example/phish", true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "/session", true));
    }

    @Test
    public void choosesSafeOfflineRetryUrlAcrossFailedSavedAndOriginFallback() {
        // Prefers the failed allowlisted in-app route over an older saved route.
        assertEquals(
            "https://souls.house/accounts/abc/chats/eVwpdj?room=main",
            HouseNavigationPolicy.chooseOfflineRetryUrl(
                ORIGIN,
                "https://souls.house/accounts/abc/chats/eVwpdj?room=main&token=secret",
                "/accounts/abc/computers",
                true
            )
        );

        // Falls back to saved route when failed URL is auth/one-shot/cross-origin/offline.html.
        assertEquals(
            "https://souls.house/accounts/abc/computers",
            HouseNavigationPolicy.chooseOfflineRetryUrl(
                ORIGIN,
                "https://souls.house/email-confirmation?token=abc",
                "/accounts/abc/computers",
                true
            )
        );
        assertEquals(
            "https://souls.house/accounts/abc/computers",
            HouseNavigationPolicy.chooseOfflineRetryUrl(
                ORIGIN,
                "http://localhost/offline.html",
                "/accounts/abc/computers",
                true
            )
        );

        // Falls back to configured origin root when neither failed URL nor saved path is allowlisted.
        assertEquals(
            "https://souls.house/",
            HouseNavigationPolicy.chooseOfflineRetryUrl(
                ORIGIN,
                "https://evil.example/accounts/abc/chats/eVwpdj",
                "/session/new",
                true
            )
        );

        // Supports custom staging/dev origins when configured.
        assertEquals(
            "http://10.0.2.2:3000/",
            HouseNavigationPolicy.chooseOfflineRetryUrl(
                "http://10.0.2.2:3000",
                null,
                null,
                false
            )
        );
    }

    @Test
    public void detectsCapacitorErrorPageUrlsWithoutMatchingAppOrigin() {
        assertTrue(HouseNavigationPolicy.isErrorPageUrl("http://localhost/offline.html", "http://localhost/offline.html"));
        assertTrue(HouseNavigationPolicy.isErrorPageUrl("http://localhost/offline.html?retry=1#top", "http://localhost/offline.html"));
        assertTrue(HouseNavigationPolicy.isErrorPageUrl("HTTP://LOCALHOST/offline.html", "http://localhost/offline.html"));
        assertFalse(HouseNavigationPolicy.isErrorPageUrl("https://souls.house/offline.html", "http://localhost/offline.html"));
        assertFalse(HouseNavigationPolicy.isErrorPageUrl("https://souls.house/", "http://localhost/offline.html"));
        assertFalse(HouseNavigationPolicy.isErrorPageUrl(null, "http://localhost/offline.html"));
        assertFalse(HouseNavigationPolicy.isErrorPageUrl("http://localhost/offline.html", null));
    }
}
