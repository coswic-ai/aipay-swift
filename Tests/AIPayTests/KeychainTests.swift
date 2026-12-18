#if canImport(Security)
  import Foundation
  import Security
  import XCTest

  @testable import AIPay

  /// Runs only on Apple platforms (the Keychain is not on Linux).
  final class KeychainTokenStoreTests: XCTestCase {
    private var stores: [KeychainTokenStore] = []

    /// The keychain cannot be used on this test host: no entitlement (an unsigned test binary), the login
    /// keychain locked (a CI machine) or no keychain at all.
    static let unavailable: Set<OSStatus> = [errSecMissingEntitlement, errSecInteractionNotAllowed, errSecNotAvailable]

    override func tearDown() async throws {
      for store in stores { try? await store.remove() }
      stores = []
    }

    private func makeStore(account: String = "client") -> KeychainTokenStore {
      #if os(macOS)
        // `swift test` runs an unsigned binary: the data protection keychain would refuse it (-34018).
        let store = KeychainTokenStore(
          service: "ai.coswic.aipay.tests.\(UUID().uuidString)", account: account, useDataProtectionKeychain: false)
      #else
        let store = KeychainTokenStore(service: "ai.coswic.aipay.tests.\(UUID().uuidString)", account: account)
      #endif
      stores.append(store)
      return store
    }

    private func sample(_ access: String, refresh: String? = "r-1") -> TokenSet {
      TokenSet(
        accessToken: access, refreshToken: refresh, idToken: nil, expiresInSeconds: 900,
        scope: "openid email offline_access", tokenType: "bearer", expiresAt: Date(timeIntervalSince1970: 1_800_000_900))
    }

    /// Skips instead of failing when this test host cannot use the keychain (see `unavailable`). The run before
    /// publishing sets AIPAY_REQUIRE_KEYCHAIN=1: there a skip is a failure.
    private func keychain<T>(_ body: () async throws -> T) async throws -> T {
      do {
        return try await body()
      } catch let error as KeychainError where Self.unavailable.contains(error.status) {
        if ProcessInfo.processInfo.environment["AIPAY_REQUIRE_KEYCHAIN"] == "1" {
          XCTFail("AIPAY_REQUIRE_KEYCHAIN=1 but the keychain is unusable here: \(error)")
          throw error
        }
        throw XCTSkip("this test host has no usable keychain: \(error)")
      }
    }

    func testSaveLoadReplaceRemove() async throws {
      let store = makeStore()
      let none = try await keychain { try await store.load() }
      XCTAssertNil(none)
      try await keychain { try await store.save(sample("a-1")) }
      let first = try await store.load()
      XCTAssertEqual(first, sample("a-1"))
      try await store.save(sample("a-2", refresh: "r-2"))  // the update path
      let second = try await store.load()
      XCTAssertEqual(second, sample("a-2", refresh: "r-2"))
      try await store.remove()
      let removed = try await store.load()
      XCTAssertNil(removed)
      try await store.remove()  // removing nothing is not an error
    }

    func testAccountsAreSeparate() async throws {
      let one = makeStore(account: "client-one")
      let other = KeychainTokenStore(
        service: one.service, account: "client-two", accessGroup: nil, useDataProtectionKeychain: one.useDataProtectionKeychain)
      stores.append(other)
      try await keychain { try await one.save(sample("a-one")) }
      let empty = try await other.load()
      XCTAssertNil(empty)
      try await other.save(sample("a-two"))
      let loadedOne = try await one.load()
      let loadedTwo = try await other.load()
      XCTAssertEqual(loadedOne?.accessToken, "a-one")
      XCTAssertEqual(loadedTwo?.accessToken, "a-two")
    }

    func testUnreadableItemIsDeleted() async throws {
      let store = makeStore()
      var item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: store.service,
        kSecAttrAccount as String: store.account,
        kSecValueData as String: Data("not json".utf8),
      ]
      #if os(macOS)
        if store.useDataProtectionKeychain { item[kSecUseDataProtectionKeychain as String] = true }
      #endif
      let added = SecItemAdd(item as CFDictionary, nil)
      if Self.unavailable.contains(added) { throw XCTSkip("this test host has no usable keychain (\(added))") }
      XCTAssertEqual(added, errSecSuccess)
      let loaded = try await store.load()
      XCTAssertNil(loaded)
      var query = item
      query.removeValue(forKey: kSecValueData as String)
      XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, nil), errSecItemNotFound)
    }
  }
#endif
