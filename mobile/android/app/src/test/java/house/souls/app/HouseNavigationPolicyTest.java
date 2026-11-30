package house.souls.app;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNull;

import org.junit.Test;

public class HouseNavigationPolicyTest {
    private static final String ORIGIN = "https://souls.house";

    @Test
    public void persistsSameOriginPathsAndQueriesWithoutFragments() {
        assertEquals(
            "/accounts/abc/chats/eVwpdj?tab=messages",
            HouseNavigationPolicy.normalizePersistablePath(
                "https://souls.house/accounts/abc/chats/eVwpdj?tab=messages#latest",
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
    public void ignoresRootAndAuthOrOfflinePaths() {
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/session/new", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/login", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/logout", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/sign_out", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/passwords/new", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://souls.house/offline.html", ORIGIN, true));
    }

    @Test
    public void rejectsCrossOriginAndProtocolRelativeValues() {
        assertNull(HouseNavigationPolicy.normalizePersistablePath("https://evil.example/accounts/1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.normalizePersistablePath("http://souls.house/accounts/1", ORIGIN, true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "//evil.example/phish", true));
        assertNull(HouseNavigationPolicy.buildRestoredUrl(ORIGIN, "/session", true));
    }
}
