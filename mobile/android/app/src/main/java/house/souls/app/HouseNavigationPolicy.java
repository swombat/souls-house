package house.souls.app;

import java.net.URI;
import java.util.Locale;

/**
 * Pure, JVM-testable policy for persisting and restoring the last visited
 * same-origin in-app path across cold launches.
 */
final class HouseNavigationPolicy {
    private static final String[] EXCLUDED_PREFIXES = new String[] {
        "/session",
        "/login",
        "/logout",
        "/sign_out",
        "/passwords",
        "/offline.html",
    };

    private HouseNavigationPolicy() {}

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
        String lower = rawPath.toLowerCase(Locale.ROOT);
        for (String prefix : EXCLUDED_PREFIXES) {
            if (lower.equals(prefix) || lower.startsWith(prefix + "/")) {
                return null;
            }
        }
        if (rawQuery != null && !rawQuery.isEmpty()) {
            if (rawQuery.contains("\r") || rawQuery.contains("\n")) return null;
            return rawPath + "?" + rawQuery;
        }
        return rawPath;
    }
}
