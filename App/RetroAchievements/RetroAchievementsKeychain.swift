// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Security

protocol RetroAchievementsCredentialStore: Sendable {
    func save(username: String, token: String) -> Bool
    func load() -> (username: String, token: String)?
    func clear()
}

final class RetroAchievementsKeychain: RetroAchievementsCredentialStore, @unchecked Sendable {
    static let shared = RetroAchievementsKeychain()
    private let service: String

    init(service: String = "com.claw.retroachievements.auth") {
        self.service = service
    }

    func save(username: String, token: String) -> Bool {
        guard !username.isEmpty, !token.isEmpty,
              let tokenData = token.data(using: .utf8) else {
            return false
        }
        clear()
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: username,
            kSecValueData: tokenData,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        return status == errSecSuccess
    }

    func load() -> (username: String, token: String)? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnAttributes: true,
            kSecReturnData: true
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let dict = result as? [CFString: Any],
              let account = dict[kSecAttrAccount] as? String,
              let data = dict[kSecValueData] as? Data,
              let token = String(data: data, encoding: .utf8),
              !account.isEmpty, !token.isEmpty else {
            return nil
        }
        return (account, token)
    }

    func clear() {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service
        ]
        SecItemDelete(query as CFDictionary)
    }
}
