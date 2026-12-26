import Foundation
import Security

protocol WiFiPasswordStoring: Sendable {
    func load() async throws -> String?
    func save(_ password: String) async throws
    func delete() async throws
}

enum WiFiPasswordStoreError: LocalizedError, Equatable {
    case invalidPassword
    case unavailable

    var errorDescription: String? {
        switch self {
        case .invalidPassword: L10n.text("Enter a Wi-Fi password before saving it.")
        case .unavailable: L10n.text("The Wi-Fi password could not be accessed securely.")
        }
    }
}

actor KeychainWiFiPasswordStore: WiFiPasswordStoring {
    private let service = "com.gentleai.r1plus.camera-wifi"
    private let account = "Freedconn"

    static let itemContract: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecAttrSynchronizable as String: false
    ]

    func load() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = result as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw WiFiPasswordStoreError.unavailable
        }
        return password
    }

    func save(_ password: String) throws {
        guard password.count >= 8, let data = password.data(using: .utf8) else {
            throw WiFiPasswordStoreError.invalidPassword
        }
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if updateStatus == errSecSuccess { return }
        guard updateStatus == errSecItemNotFound else { throw WiFiPasswordStoreError.unavailable }

        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            throw WiFiPasswordStoreError.unavailable
        }
    }

    func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw WiFiPasswordStoreError.unavailable
        }
    }

    private var baseQuery: [String: Any] {
        var query = Self.itemContract
        query[kSecAttrService as String] = service
        query[kSecAttrAccount as String] = account
        return query
    }
}

actor InMemoryWiFiPasswordStore: WiFiPasswordStoring {
    private var password: String?

    init(password: String? = nil) { self.password = password }

    func load() -> String? { password }

    func save(_ password: String) throws {
        guard password.count >= 8 else { throw WiFiPasswordStoreError.invalidPassword }
        self.password = password
    }

    func delete() { password = nil }
}
