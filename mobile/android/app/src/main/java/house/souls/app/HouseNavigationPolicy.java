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

    private HouseNavigationPolicy() {}

    /**
     * Returns the sanitized URL to restore on cold launch or Recents task
     * recreation, or null when a deep link takes priority or no allowlisted
     * route is saved.
     */
    static String chooseRestoreUrl(
        boolean hasDeepLink,
        String configuredOrigin,
        String savedPath,
        boolean requireHttps
    ) {
        if (hasDeepLink) {
            return null;
        }
        return buildRestoredUrl(configuredOrigin, savedPath, requireHttps);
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

    /**
     * Chooses the safe in-app URL to load when retrying from the bundled
     * offline error page. Never replays auth, callback, one-shot, or
     * cross-origin URLs; falls back to the configured origin root.
     */
    static String chooseOfflineRetryUrl(
        String configuredOrigin,
        String failedUrl,
        String savedPath,
        boolean requireHttps
    ) {
        String normalizedOrigin = HousePhoneGuard.configuredNormalizedOrigin(configuredOrigin, requireHttps);
        if (normalizedOrigin == null) return null;

        String validatedFailedPath = normalizePersistablePath(failedUrl, normalizedOrigin, requireHttps);
        if (validatedFailedPath != null) {
            return normalizedOrigin + validatedFailedPath;
        }
        String restored = buildRestoredUrl(normalizedOrigin, savedPath, requireHttps);
        if (restored != null) {
            return restored;
        }
        return normalizedOrigin + "/";
    }

    /**
     * Returns true when candidateUrl points to Capacitor's local error page
     * (ignoring query/fragment), so WebView navigation never launches
     * http://localhost/offline.html in an external browser.
     */
    static boolean isErrorPageUrl(String candidateUrl, String errorUrl) {
        if (candidateUrl == null || errorUrl == null) return false;
        String trimmedCandidate = candidateUrl.trim();
        String trimmedError = errorUrl.trim();
        if (trimmedCandidate.isEmpty() || trimmedError.isEmpty()) return false;
        try {
            URI c = URI.create(trimmedCandidate);
            URI e = URI.create(trimmedError);
            if (c.getScheme() == null || e.getScheme() == null) return false;
            if (!c.getScheme().equalsIgnoreCase(e.getScheme())) return false;
            String cHost = c.getHost() == null ? "" : c.getHost().toLowerCase(Locale.ROOT);
            String eHost = e.getHost() == null ? "" : e.getHost().toLowerCase(Locale.ROOT);
            if (!cHost.equals(eHost)) return false;
            if (c.getPort() != e.getPort()) return false;
            String cPath = c.getRawPath() == null ? "" : c.getRawPath();
            String ePath = e.getRawPath() == null ? "" : e.getRawPath();
            return cPath.equals(ePath);
        } catch (Exception ex) {
            return false;
        }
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
