import CryptoKit
import Foundation
import Security

/// Keychain-backed storage for the phone installation secret and device credential.
/// Uses AfterFirstUnlockThisDeviceOnly so credentials never migrate via iCloud backup
/// and never cross into WebView JavaScript.
final class HousePhoneStore: CompanionBindingStore {
    private let service = "house.souls.app.phone"
    private let installSecretKey = "installation_secret"
    private let deviceCredentialKey = "device_credential"
    private let deviceIdKey = "device_id"
    private let serverOriginKey = "server_origin"
    private let pendingStopShareIdKey = "pending_stop_share_id"
    private let lock = NSLock()

    func getOrCreateInstallationSecret() -> String {
        lock.lock()
        defer { lock.unlock() }
        if let existing = read(key: installSecretKey), !existing.isEmpty {
            return existing
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let encoded = Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let secret = "shpi_\(encoded)"
        save(key: installSecretKey, value: secret)
        return secret
    }

    func getInstallationDigest() -> String {
        let secret = getOrCreateInstallationSecret()
        let digest = SHA256.hash(data: Data(secret.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    var deviceCredential: String? {
        lock.lock()
        defer { lock.unlock() }
        return read(key: deviceCredentialKey)
    }

    var deviceId: String? {
        lock.lock()
        defer { lock.unlock() }
        return read(key: deviceIdKey)
    }

    var serverOrigin: String? {
        lock.lock()
        defer { lock.unlock() }
        return read(key: serverOriginKey)
    }

    var isEnrolled: Bool {
        guard let cred = deviceCredential else { return false }
        return !cred.isEmpty
    }

    func saveDeviceBinding(deviceId: String, deviceCredential: String, serverOrigin: String) {
        lock.lock()
        defer { lock.unlock() }
        save(key: deviceIdKey, value: deviceId)
        save(key: deviceCredentialKey, value: deviceCredential)
        save(key: serverOriginKey, value: serverOrigin)
    }

    func updateDeviceCredential(_ credential: String) {
        lock.lock()
        defer { lock.unlock() }
        save(key: deviceCredentialKey, value: credential)
    }

    func clearDeviceBinding() {
        lock.lock()
        defer { lock.unlock() }
        delete(key: deviceIdKey)
        delete(key: deviceCredentialKey)
        delete(key: pendingStopShareIdKey)
    }

    var pendingStopShareId: String? {
        lock.lock()
        defer { lock.unlock() }
        return read(key: pendingStopShareIdKey)
    }

    func setPendingStopShareId(_ shareId: String) {
        guard !shareId.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        save(key: pendingStopShareIdKey, value: shareId)
    }

    func clearPendingStopShareId(_ shareId: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard let current = read(key: pendingStopShareIdKey) else { return }
        if shareId == nil || shareId!.isEmpty || current == shareId {
            delete(key: pendingStopShareIdKey)
        }
    }

    private func baseQuery(key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    private func read(key: String) -> String? {
        var query = baseQuery(key: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func save(key: String, value: String) {
        delete(key: key)
        var query = baseQuery(key: key)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(query as CFDictionary, nil)
    }

    private func delete(key: String) {
        SecItemDelete(baseQuery(key: key) as CFDictionary)
    }
}
