import Foundation

/// Pure, Foundation-only policy for persisting and restoring the last visited
/// same-origin in-app path across cold launches.
enum HouseNavigationPolicy {
    private static let excludedPrefixes = [
        "/session",
        "/login",
        "/logout",
        "/sign_out",
        "/passwords",
        "/offline.html",
    ]

    private struct ParsedOrigin {
        let scheme: String
        let host: String
        let effectivePort: Int
        let normalized: String
    }

    private static func parseOrigin(_ rawURL: String?, requireHTTPS: Bool) -> ParsedOrigin? {
        guard let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(),
              !host.isEmpty,
              comps.user == nil,
              comps.password == nil else {
            return nil
        }
        if requireHTTPS {
            guard scheme == "https" else { return nil }
        } else {
            guard scheme == "https" || scheme == "http" else { return nil }
        }
        let defaultPort = (scheme == "https") ? 443 : 80
        let effectivePort = comps.port ?? defaultPort
        guard (1...65535).contains(effectivePort) else { return nil }
        let normalized = (effectivePort == defaultPort)
            ? "\(scheme)://\(host)"
            : "\(scheme)://\(host):\(effectivePort)"
        return ParsedOrigin(scheme: scheme, host: host, effectivePort: effectivePort, normalized: normalized)
    }

    static func normalizePersistablePath(urlString: String?, configuredOrigin: String?, requireHTTPS: Bool) -> String? {
        guard let raw = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let allowed = parseOrigin(configuredOrigin, requireHTTPS: requireHTTPS),
              let current = parseOrigin(raw, requireHTTPS: requireHTTPS),
              allowed.scheme == current.scheme,
              allowed.host == current.host,
              allowed.effectivePort == current.effectivePort,
              let comps = URLComponents(string: raw) else {
            return nil
        }
        let rawPath = comps.percentEncodedPath
        let rawQuery = comps.percentEncodedQuery
        return validateRelativePath(rawPath: rawPath, rawQuery: rawQuery)
    }

    static func buildRestoredURL(configuredOrigin: String?, savedPath: String?, requireHTTPS: Bool) -> URL? {
        guard let allowed = parseOrigin(configuredOrigin, requireHTTPS: requireHTTPS),
              let saved = savedPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty,
              saved.hasPrefix("/"),
              !saved.hasPrefix("//"),
              !saved.contains("\r"),
              !saved.contains("\n") else {
            return nil
        }
        let candidate = allowed.normalized + saved
        guard let validated = normalizePersistablePath(
            urlString: candidate,
            configuredOrigin: allowed.normalized,
            requireHTTPS: requireHTTPS
        ) else {
            return nil
        }
        return URL(string: allowed.normalized + validated)
    }

    private static func validateRelativePath(rawPath: String, rawQuery: String?) -> String? {
        guard !rawPath.isEmpty,
              rawPath != "/",
              rawPath.hasPrefix("/"),
              !rawPath.hasPrefix("//"),
              !rawPath.contains("\r"),
              !rawPath.contains("\n") else {
            return nil
        }
        let lower = rawPath.lowercased()
        for prefix in excludedPrefixes {
            if lower == prefix || lower.hasPrefix(prefix + "/") {
                return nil
            }
        }
        if let query = rawQuery, !query.isEmpty {
            guard !query.contains("\r"), !query.contains("\n") else { return nil }
            return "\(rawPath)?\(query)"
        }
        return rawPath
    }
}
