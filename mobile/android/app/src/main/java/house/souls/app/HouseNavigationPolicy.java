package house.souls.app;

import java.net.URI;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.regex.Pattern;

/**
 * Pure, JVM-testable policy for persisting and restoring the last visited
 * same-origin in-app path across cold launches and task restoration.
 *
 * Uses an explicit allowlist of stable in-app destinations and safe query
 * parameters so one-shot, auth, callback, or credential-bearing URLs are
 * never persisted or replayed.
 */
final class HouseNavigationPolicy {
    private static final Pattern SAFE_ID_PATTERN = Pattern.compile("^[A-Za-z0-9_-]{1,64}$");
    private static final Pattern SAFE_QUERY_VALUE_PATTERN = Pattern.compile("^[A-Za-z0-9_.-]{1,64}$");

    private static final Set<String> ALLOWED_ACCOUNT_SECTIONS = new HashSet<>(Arrays.asList(
        "chats",
        "computers",
        "residents",
        "rhythms",
        "field",
        "whiteboards",
        "rooms",
        "notices",
        "practices",
        "glossary",
        "interface",
        "tags",
        "features",
        "billing",
        "costs",
        "users",
        "services",
        "personal_services",
        "integrations",
        "external_access",
        "portability",
        "edit"
    ));

    private static final Set<String> ALLOWED_ADMIN_SECTIONS = new HashSet<>(Arrays.asList(
        "dashboard",
        "residents",
        "accounts",
        "jobs",
        "notices",
        "settings"
    ));

    private static final Set<String> ALLOWED_QUERY_KEYS = new HashSet<>(Arrays.asList(
        "room",
        "tab",
        "tag",
        "item",
        "filter",
        "archived"
    ));

    enum RestoreAction {
        NONE,
        KEEP_WEBVIEW_STATE,
        LOAD_SAVED_URL
    }

    static final class RestoreDecision {
        final RestoreAction action;
        final String url;

        RestoreDecision(RestoreAction action, String url) {
            this.action = action;
            this.url = url;
        }
    }

    private HouseNavigationPolicy() {}

    static RestoreDecision chooseRestoreAction(
        boolean hasDeepLink,
        boolean webViewHistoryRestored,
        String configuredOrigin,
        String savedPath,
        boolean requireHttps
    ) {
        if (hasDeepLink) {
            return new RestoreDecision(RestoreAction.NONE, null);
        }
        if (webViewHistoryRestored) {
            return new RestoreDecision(RestoreAction.KEEP_WEBVIEW_STATE, null);
        }
        String restoredUrl = buildRestoredUrl(configuredOrigin, savedPath, requireHttps);
        if (restoredUrl != null) {
            return new RestoreDecision(RestoreAction.LOAD_SAVED_URL, restoredUrl);
        }
        return new RestoreDecision(RestoreAction.NONE, null);
    }

    static boolean isSafeToPreserveWebViewState(String rawUrl, String configuredOrigin, boolean requireHttps) {
        if (rawUrl == null || configuredOrigin == null) return false;
        if (!HousePhoneGuard.isAllowedDocumentUrl(rawUrl, configuredOrigin, requireHttps)) {
            return false;
        }
        try {
            URI uri = URI.create(rawUrl.trim());
            String rawPath = uri.getRawPath();
            String rawQuery = uri.getRawQuery();
            if ((rawPath == null || rawPath.isEmpty() || "/".equals(rawPath))
                && (rawQuery == null || rawQuery.isEmpty())) {
                return true;
            }
        } catch (Exception ignored) {
            return false;
        }
        return normalizePersistablePath(rawUrl, configuredOrigin, requireHttps) != null;
    }

    static String normalizePersistablePath(String rawUrl, String configuredOrigin, boolean requireHttps) {
        if (rawUrl == null || configuredOrigin == null) return null;
        if (!HousePhoneGuard.isAllowedDocumentUrl(rawUrl, configuredOrigin, requireHttps)) {
            return null;
        }
        try {
            URI uri = URI.create(rawUrl.trim());
            String rawPath = uri.getRawPath();
            String rawQuery = uri.getRawQuery();
            return validateRelativePath(rawPath, rawQuery);
        } catch (Exception e) {
            return null;
        }
    }

    static String buildRestoredUrl(String configuredOrigin, String savedPath, boolean requireHttps) {
        if (configuredOrigin == null || savedPath == null || savedPath.isEmpty()) return null;
        String normalizedOrigin = HousePhoneGuard.configuredNormalizedOrigin(configuredOrigin, requireHttps);
        if (normalizedOrigin == null) return null;

        String trimmed = savedPath.trim();
        if (!trimmed.startsWith("/") || trimmed.startsWith("//") || trimmed.contains("\r") || trimmed.contains("\n")) {
            return null;
        }
        String candidate = normalizedOrigin + trimmed;
        String validated = normalizePersistablePath(candidate, normalizedOrigin, requireHttps);
        return validated != null ? normalizedOrigin + validated : null;
    }

    private static String validateRelativePath(String rawPath, String rawQuery) {
        if (rawPath == null || rawPath.isEmpty() || "/".equals(rawPath)) {
            return null;
        }
        if (!rawPath.startsWith("/") || rawPath.startsWith("//") || rawPath.contains("\r") || rawPath.contains("\n")) {
            return null;
        }
        String trimmedPath = rawPath.length() > 1 && rawPath.endsWith("/")
            ? rawPath.substring(0, rawPath.length() - 1)
            : rawPath;
        String[] parts = trimmedPath.substring(1).split("/", -1);
        for (String part : parts) {
            if (part.isEmpty() || ".".equals(part) || "..".equals(part) || part.contains("%")) {
                return null;
            }
        }
        if (!isAllowedDestination(parts)) {
            return null;
        }
        String filteredQuery = filterAllowedQuery(rawQuery);
        if (filteredQuery != null && !filteredQuery.isEmpty()) {
            return trimmedPath + "?" + filteredQuery;
        }
        return trimmedPath;
    }

    private static boolean isAllowedDestination(String[] parts) {
        if (parts.length == 0) return false;
        String head = parts[0].toLowerCase(Locale.ROOT);

        if ("accounts".equals(head)) {
            if (parts.length < 2 || !isSafeId(parts[1])) return false;
            if (parts.length == 2) return true;

            String section = parts[2].toLowerCase(Locale.ROOT);
            if (parts.length == 3) {
                return ALLOWED_ACCOUNT_SECTIONS.contains(section);
            }
            if ("chats".equals(section)) {
                if (!isSafeId(parts[3])) return false;
                if (parts.length == 4) return true;
                if (parts.length == 5) {
                    String sub = parts[4].toLowerCase(Locale.ROOT);
                    return "activity".equals(sub) || "commitments".equals(sub);
                }
                return false;
            }
            if ("residents".equals(section)) {
                return parts.length == 5
                    && isSafeId(parts[3])
                    && "edit".equals(parts[4].toLowerCase(Locale.ROOT));
            }
            if ("rhythms".equals(section)) {
                return parts.length == 4 && isSafeId(parts[3]);
            }
            if ("field".equals(section)) {
                String sub = parts[3].toLowerCase(Locale.ROOT);
                if (parts.length == 4) {
                    return "tables".equals(sub) || "voices".equals(sub);
                }
                return parts.length == 5 && "tables".equals(sub) && isSafeId(parts[4]);
            }
            return false;
        }

        if ("user".equals(head)) {
            return parts.length == 2 && "edit".equals(parts[1].toLowerCase(Locale.ROOT));
        }
        if ("changelog".equals(head)) {
            if (parts.length == 1) return true;
            return parts.length == 2 && isSafeId(parts[1]);
        }
        if ("features".equals(head) || "pricing".equals(head)) {
            return parts.length == 1;
        }
        if ("admin".equals(head)) {
            return parts.length == 2 && ALLOWED_ADMIN_SECTIONS.contains(parts[1].toLowerCase(Locale.ROOT));
        }
        return false;
    }

    private static boolean isSafeId(String segment) {
        return segment != null && SAFE_ID_PATTERN.matcher(segment).matches();
    }

    private static String filterAllowedQuery(String rawQuery) {
        if (rawQuery == null || rawQuery.isEmpty()) return null;
        if (rawQuery.contains("\r") || rawQuery.contains("\n")) return null;

        String[] pairs = rawQuery.split("&");
        List<String> kept = new ArrayList<>();
        for (String pair : pairs) {
            int eq = pair.indexOf('=');
            if (eq <= 0 || eq == pair.length() - 1) continue;
            String key = pair.substring(0, eq).toLowerCase(Locale.ROOT);
            String value = pair.substring(eq + 1);
            if (ALLOWED_QUERY_KEYS.contains(key) && SAFE_QUERY_VALUE_PATTERN.matcher(value).matches()) {
                kept.add(key + "=" + value);
            }
        }
        if (kept.isEmpty()) return null;
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < kept.size(); i++) {
            if (i > 0) sb.append('&');
            sb.append(kept.get(i));
        }
        return sb.toString();
    }
}
