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

        if failures > 0 {
            exit(1)
        }
        print("HouseNavigationPolicyTests: all assertions passed")
    }
}
