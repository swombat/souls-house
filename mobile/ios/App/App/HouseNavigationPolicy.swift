import Foundation

/// Pure, Foundation-only policy for persisting and restoring the last visited
/// same-origin in-app path across cold launches.
///
/// Uses an explicit allowlist of stable in-app destinations and safe query
/// parameters so one-shot, auth, callback, or credential-bearing URLs are
/// never persisted or replayed.
enum HouseNavigationPolicy {
    private static let allowedAccountSections: Set<String> = [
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
        "edit",
    ]

    private static let allowedAdminSections: Set<String> = [
        "dashboard",
        "residents",
        "accounts",
        "jobs",
        "notices",
        "settings",
    ]

    private static let allowedQueryKeys: Set<String> = [
        "room",
        "tab",
        "tag",
        "item",
        "filter",
        "archived",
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

    /// Chooses the safe in-app URL to load when retrying from the bundled
    /// offline error page. Never replays auth, callback, one-shot, or
    /// cross-origin URLs; falls back to the configured origin root.
    static func chooseOfflineRetryURL(
        configuredOrigin: String?,
        failedURL: String?,
        savedPath: String?,
        requireHTTPS: Bool
    ) -> URL? {
        guard let allowed = parseOrigin(configuredOrigin, requireHTTPS: requireHTTPS) else {
            return nil
        }
        if let validatedFailed = normalizePersistablePath(
            urlString: failedURL,
            configuredOrigin: allowed.normalized,
            requireHTTPS: requireHTTPS
        ), let url = URL(string: allowed.normalized + validatedFailed) {
            return url
        }
        if let restored = buildRestoredURL(
            configuredOrigin: allowed.normalized,
            savedPath: savedPath,
            requireHTTPS: requireHTTPS
        ) {
            return restored
        }
        return URL(string: allowed.normalized + "/")
    }

    /// Returns true when candidateURL points to Capacitor's local error page
    /// (ignoring query/fragment).
    static func isErrorPageURL(candidateURL: String?, errorURL: String?) -> Bool {
        guard let rawCandidate = candidateURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              let rawError = errorURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCandidate.isEmpty,
              !rawError.isEmpty,
              let c = URLComponents(string: rawCandidate),
              let e = URLComponents(string: rawError),
              let cScheme = c.scheme?.lowercased(),
              let eScheme = e.scheme?.lowercased(),
              cScheme == eScheme else {
            return false
        }
        let cHost = c.host?.lowercased() ?? ""
        let eHost = e.host?.lowercased() ?? ""
        return cHost == eHost && c.port == e.port && c.percentEncodedPath == e.percentEncodedPath
    }

    /// Builds a safely JSON-quoted JS snippet setting window.__SOULS_RETRY_URL__
    /// on the bundled offline page.
    static func retryScript(retryURL: URL) -> String? {
        guard let data = try? JSONSerialization.data(
            withJSONObject: [retryURL.absoluteString],
            options: [.withoutEscapingSlashes]
        ),
              let encoded = String(data: data, encoding: .utf8),
              encoded.count >= 2 else {
            return nil
        }
        let quoted = String(encoded.dropFirst().dropLast())
        return "window.__SOULS_RETRY_URL__ = \(quoted);if (typeof window.__soulsSetRetryUrl === 'function') { window.__soulsSetRetryUrl(\(quoted)); }"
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
        let trimmedPath: String
        if rawPath.count > 1 && rawPath.hasSuffix("/") {
            trimmedPath = String(rawPath.dropLast())
        } else {
            trimmedPath = rawPath
        }
        let parts = trimmedPath.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." || part.contains("%") {
                return nil
            }
        }
        guard isAllowedDestination(parts) else {
            return nil
        }
        if let filteredQuery = filterAllowedQuery(rawQuery), !filteredQuery.isEmpty {
            return "\(trimmedPath)?\(filteredQuery)"
        }
        return trimmedPath
    }

    private static func isAllowedDestination(_ parts: [String]) -> Bool {
        guard !parts.isEmpty else { return false }
        let head = parts[0].lowercased()

        if head == "accounts" {
            guard parts.count >= 2, isSafeId(parts[1]) else { return false }
            if parts.count == 2 { return true }

            let section = parts[2].lowercased()
            if parts.count == 3 {
                return allowedAccountSections.contains(section)
            }
            if section == "chats" {
                guard isSafeId(parts[3]) else { return false }
                if parts.count == 4 { return true }
                if parts.count == 5 {
                    let sub = parts[4].lowercased()
                    return sub == "activity" || sub == "commitments"
                }
                return false
            }
            if section == "residents" {
                return parts.count == 5 && isSafeId(parts[3]) && parts[4].lowercased() == "edit"
            }
            if section == "rhythms" {
                return parts.count == 4 && isSafeId(parts[3])
            }
            if section == "field" {
                let sub = parts[3].lowercased()
                if parts.count == 4 {
                    return sub == "tables" || sub == "voices"
                }
                return parts.count == 5 && sub == "tables" && isSafeId(parts[4])
            }
            return false
        }

        if head == "user" {
            return parts.count == 2 && parts[1].lowercased() == "edit"
        }
        if head == "changelog" {
            if parts.count == 1 { return true }
            return parts.count == 2 && isSafeId(parts[1])
        }
        if head == "features" || head == "pricing" {
            return parts.count == 1
        }
        if head == "admin" {
            return parts.count == 2 && allowedAdminSections.contains(parts[1].lowercased())
        }
        return false
    }

    private static func isSafeId(_ segment: String) -> Bool {
        guard (1...64).contains(segment.count) else { return false }
        return segment.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 90) // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar.value == 45 // -
                || scalar.value == 95 // _
        }
    }

    private static func isSafeQueryValue(_ value: String) -> Bool {
        guard (1...64).contains(value.count) else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || scalar.value == 45 // -
                || scalar.value == 46 // .
                || scalar.value == 95 // _
        }
    }

    private static func filterAllowedQuery(_ rawQuery: String?) -> String? {
        guard let query = rawQuery, !query.isEmpty,
              !query.contains("\r"), !query.contains("\n") else {
            return nil
        }
        var kept: [String] = []
        for pair in query.split(separator: "&") {
            guard let eqIdx = pair.firstIndex(of: "=") else { continue }
            let key = String(pair[..<eqIdx]).lowercased()
            let valueStart = pair.index(after: eqIdx)
            guard !key.isEmpty, valueStart < pair.endIndex else { continue }
            let value = String(pair[valueStart...])
            if allowedQueryKeys.contains(key) && isSafeQueryValue(value) {
                kept.append("\(key)=\(value)")
            }
        }
        return kept.isEmpty ? nil : kept.joined(separator: "&")
    }
}
