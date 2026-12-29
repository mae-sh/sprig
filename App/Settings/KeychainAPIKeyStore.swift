import Foundation
import Security
import SprigCore
import os

/// The API key, as a generic password in the login keychain. Never in user defaults, never
/// logged: errors are logged by their status only.
///
/// macOS lets the app that saved the item read it without asking, by its signature. Signed with
/// sprig's own certificate (scripts/sign.sh), that holds across rebuilds; an ad-hoc build is a new
/// app to macOS, which then asks for the login password before it reads a key an earlier build saved.
struct KeychainAPIKeyStore: APIKeyStore {
    struct Failed: Error {
        let status: OSStatus
    }

    private var item: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.sprig.api-key",
            kSecAttrAccount as String: "Anthropic API key",
        ]
    }

    func read() throws -> String? {
        let query = item.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure("read", status) }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String) throws {
        let data = Data(key.utf8)
        let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw failure("update", status) }
        let added = SecItemAdd(item.merging([kSecValueData as String: data, kSecAttrLabel as String: "sprig API key"]) { $1 } as CFDictionary, nil)
        guard added == errSecSuccess else { throw failure("add", added) }
    }

    func delete() throws {
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure("delete", status) }
    }

    private func failure(_ action: String, _ status: OSStatus) -> Failed {
        Logger.app.error("API key: Keychain \(action, privacy: .public) failed (\(status, privacy: .public))")
        return Failed(status: status)
    }
}
