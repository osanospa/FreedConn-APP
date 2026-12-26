import XCTest
@testable import R1PlusApp

final class WiFiPasswordStoreTests: XCTestCase {
    func testInMemoryStoreSavesLoadsAndDeletes() async throws {
        let store = InMemoryWiFiPasswordStore()
        let initial = try await store.load()
        XCTAssertNil(initial)

        try await store.save("private-camera-password")
        let saved = try await store.load()
        XCTAssertEqual(saved, "private-camera-password")

        try await store.delete()
        let deleted = try await store.load()
        XCTAssertNil(deleted)
    }

    func testInMemoryStoreRejectsShortPasswordWithoutPersisting() async throws {
        let store = InMemoryWiFiPasswordStore(password: "existing-password")
        do {
            try await store.save("short")
            XCTFail("Expected invalid password")
        } catch {
            XCTAssertEqual(error as? WiFiPasswordStoreError, .invalidPassword)
        }
        let value = try await store.load()
        XCTAssertEqual(value, "existing-password")
    }

    func testKeychainQueriesEnforceDeviceOnlyUnlockedAndNonSynchronizableContract() throws {
        let contract = KeychainWiFiPasswordStore.itemContract

        XCTAssertEqual(contract[kSecClass as String] as? String, kSecClassGenericPassword as String)
        XCTAssertEqual(contract[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertEqual(contract[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertFalse(contract.keys.contains(kSecReturnData as String))
    }
}
