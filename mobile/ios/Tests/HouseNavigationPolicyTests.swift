import Foundation

private var failures = 0

private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    if actual != expected {
        fputs("FAIL: \(message): expected \(expected), got \(actual)\n", stderr)
        failures += 1
    }
}

private func expectNil<T>(_ actual: T?, _ message: String) {
    if actual != nil {
        fputs("FAIL: \(message): expected nil, got \(actual!)\n", stderr)
        failures += 1
    }
}

@main
struct HouseNavigationPolicyTests {
    static func main() {
        let origin = "https://souls.house"

        expectEqual(
            HouseNavigationPolicy.normalizePersistablePath(
                urlString: "https://souls.house/accounts/abc/chats/eVwpdj?tab=messages#latest",
                configuredOrigin: origin,
                requireHTTPS: true
            ),
            "/accounts/abc/chats/eVwpdj?tab=messages",
            "persists same-origin path and query without fragment"
        )
        expectEqual(
            HouseNavigationPolicy.normalizePersistablePath(
                urlString: "https://souls.house/accounts/abc/chats/eVwpdj?room=main&token=secret123&code=oauth_xyz",
                configuredOrigin: origin,
                requireHTTPS: true
            ),
            "/accounts/abc/chats/eVwpdj?room=main",
            "strips non-allowlisted query parameters like token/code"
        )
        expectEqual(
            HouseNavigationPolicy.normalizePersistablePath(
                urlString: "https://souls.house/accounts/abc/computers/",
                configuredOrigin: origin,
                requireHTTPS: true
            ),
            "/accounts/abc/computers",
            "persists devices page"
        )
        expectEqual(
            HouseNavigationPolicy.normalizePersistablePath(
                urlString: "https://souls.house/accounts/abc/field?tab=songs&item=song-42&sig=bad",
                configuredOrigin: origin,
                requireHTTPS: true
            ),
            "/accounts/abc/field?tab=songs&item=song-42",
            "keeps allowlisted field query params and strips unknown params"
        )
        expectEqual(
            HouseNavigationPolicy.buildRestoredURL(
                configuredOrigin: origin,
                savedPath: "/accounts/abc/chats/eVwpdj?tab=messages",
                requireHTTPS: true
            )?.absoluteString,
            "https://souls.house/accounts/abc/chats/eVwpdj?tab=messages",
            "restores valid saved path against configured origin"
        )

        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/", configuredOrigin: origin, requireHTTPS: true),
            "ignores root slash"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/email-confirmation?token=abc", configuredOrigin: origin, requireHTTPS: true),
            "rejects email-confirmation one-shot link"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/signup", configuredOrigin: origin, requireHTTPS: true),
            "rejects signup path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/check-email", configuredOrigin: origin, requireHTTPS: true),
            "rejects check-email path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/set-password?token=abc", configuredOrigin: origin, requireHTTPS: true),
            "rejects set-password path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/api_keys/approvals/tok_123", configuredOrigin: origin, requireHTTPS: true),
            "rejects api key approval token path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/accounts/abc/service_connections/1/pairing/link?code=xyz", configuredOrigin: origin, requireHTTPS: true),
            "rejects service connection callback path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/accounts/abc/billing/trial_return?session_id=cs_1", configuredOrigin: origin, requireHTTPS: true),
            "rejects billing trial_return callback"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/attachment_previews/signed123/photo.jpg", configuredOrigin: origin, requireHTTPS: true),
            "rejects signed attachment preview path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/unknown/route", configuredOrigin: origin, requireHTTPS: true),
            "rejects unknown non-allowlisted route"
        )
        expectNil(
            HouseNavigationPolicy.buildRestoredURL(configuredOrigin: origin, savedPath: "/email-confirmation?token=abc", requireHTTPS: true),
            "refuses to restore persisted email-confirmation path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/session/new", configuredOrigin: origin, requireHTTPS: true),
            "ignores session path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/sign_out", configuredOrigin: origin, requireHTTPS: true),
            "ignores sign_out path"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://souls.house/offline.html", configuredOrigin: origin, requireHTTPS: true),
            "ignores offline page"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "https://evil.example/accounts/1", configuredOrigin: origin, requireHTTPS: true),
            "rejects cross-origin URL"
        )
        expectNil(
            HouseNavigationPolicy.normalizePersistablePath(urlString: "http://souls.house/accounts/1", configuredOrigin: origin, requireHTTPS: true),
            "rejects http when https required"
        )
        expectNil(
            HouseNavigationPolicy.buildRestoredURL(configuredOrigin: origin, savedPath: "//evil.example/phish", requireHTTPS: true),
            "rejects protocol-relative saved path"
        )

        expectEqual(
            HouseNavigationPolicy.chooseOfflineRetryURL(
                configuredOrigin: origin,
                failedURL: "https://souls.house/accounts/abc/chats/eVwpdj?room=main&token=secret",
                savedPath: "/accounts/abc/computers",
                requireHTTPS: true
            )?.absoluteString,
            "https://souls.house/accounts/abc/chats/eVwpdj?room=main",
            "prefers sanitized failed allowlisted route for offline retry"
        )
        expectEqual(
            HouseNavigationPolicy.chooseOfflineRetryURL(
                configuredOrigin: origin,
                failedURL: "https://souls.house/email-confirmation?token=abc",
                savedPath: "/accounts/abc/computers",
                requireHTTPS: true
            )?.absoluteString,
            "https://souls.house/accounts/abc/computers",
            "falls back to saved route when failed URL is one-shot auth"
        )
        expectEqual(
            HouseNavigationPolicy.chooseOfflineRetryURL(
                configuredOrigin: origin,
                failedURL: "capacitor://localhost/offline.html",
                savedPath: nil,
                requireHTTPS: true
            )?.absoluteString,
            "https://souls.house/",
            "falls back to configured origin root when no allowlisted route is available"
        )
        expectEqual(
            HouseNavigationPolicy.isErrorPageURL(
                candidateURL: "capacitor://localhost/offline.html?retry=1",
                errorURL: "capacitor://localhost/offline.html"
            ),
            true,
            "matches Capacitor local error page ignoring query"
        )
        expectEqual(
            HouseNavigationPolicy.isErrorPageURL(
                candidateURL: "https://souls.house/offline.html",
                errorURL: "capacitor://localhost/offline.html"
            ),
            false,
            "does not treat app origin URL as local error page"
        )
        expectEqual(
            HouseNavigationPolicy.isErrorPageURL(
                candidateURL: "http://localhost/offline.html",
                errorURL: "capacitor://localhost/offline.html"
            ),
            false,
            "requires matching scheme for local error page"
        )
        if let retryURL = URL(string: "https://souls.house/accounts/abc/chats/eVwpdj") {
            expectEqual(
                HouseNavigationPolicy.retryScript(retryURL: retryURL),
                "window.__SOULS_RETRY_URL__ = \"https://souls.house/accounts/abc/chats/eVwpdj\";if (typeof window.__soulsSetRetryUrl === 'function') { window.__soulsSetRetryUrl(\"https://souls.house/accounts/abc/chats/eVwpdj\"); }",
                "builds JSON-quoted retry target injection script"
            )
        }

        if failures > 0 {
            exit(1)
        }
        print("HouseNavigationPolicyTests: all assertions passed")
    }
}
