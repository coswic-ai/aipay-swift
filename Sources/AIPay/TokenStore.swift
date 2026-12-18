import Foundation

#if canImport(Security)
  import Security
#endif

/// Where `AIPaySession` keeps the user's tokens between launches.
public protocol AIPayTokenStore: Sendable {
  /// The saved tokens, or nil when there are none.
  func load() async throws -> TokenSet?
  /// Saves (replaces) the tokens.
  func save(_ tokens: TokenSet) async throws
  /// Deletes the tokens; deleting nothing is not an error.
  func remove() async throws
}

/// Keeps tokens in memory only: the user signs in again after every launch. For tests, and for platforms
/// without a Keychain.
public actor InMemoryTokenStore: AIPayTokenStore {
  private var tokens: TokenSet?

  public init(_ tokens: TokenSet? = nil) {
    self.tokens = tokens
  }

  public func load() -> TokenSet? { tokens }
  public func save(_ tokens: TokenSet) { self.tokens = tokens }
  public func remove() { tokens = nil }
}

#if canImport(Security)
  /// Keeps tokens in the Keychain as one generic-password item, readable after the device's first
  /// unlock (so a background refresh works) and never leaving this device (not in backups, not synced
  /// to iCloud, not restored to a new phone).
  public struct KeychainTokenStore: AIPayTokenStore {
    public let service: String
    public let account: String
    /// A keychain access group, or nil for the app's default group. Only one process at a time may use
    /// the item: two processes renewing the same refresh token at once end the session.
    public let accessGroup: String?
    /// On macOS, use the data protection keychain (the iOS-style keychain). It needs an app signed with
    /// your team (`errSecMissingEntitlement`, -34018, otherwise); pass false to use the login keychain
    /// instead. Ignored on other platforms, which have only the data protection keychain.
    public let useDataProtectionKeychain: Bool

    /// - Parameters:
    ///   - service: the item's service name (default `ai.coswic.aipay`).
    ///   - account: the item's account name; one item per account (use the client_id, the default of
    ///     `AIPaySession`).
    public init(
      service: String = "ai.coswic.aipay", account: String, accessGroup: String? = nil,
      useDataProtectionKeychain: Bool = true
    ) {
      self.service = service
      self.account = account
      self.accessGroup = accessGroup
      self.useDataProtectionKeychain = useDataProtectionKeychain
    }

    /// Whether the item lives in the data protection keychain, where accessibility classes apply.
    private var inDataProtectionKeychain: Bool {
      #if os(macOS)
        useDataProtectionKeychain
      #else
        true
      #endif
    }

    private func baseQuery() -> [String: Any] {
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
      ]
      if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
      #if os(macOS)
        if useDataProtectionKeychain { query[kSecUseDataProtectionKeychain as String] = true }
      #endif
      return query
    }

    public func load() async throws -> TokenSet? {
      var query = baseQuery()
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      if status == errSecItemNotFound { return nil }
      guard status == errSecSuccess else { throw KeychainError(status: status, operation: "read") }
      guard let data = result as? Data, let tokens = try? JSONDecoder().decode(TokenSet.self, from: data) else {
        // An item this SDK cannot read is no session: delete it rather than fail every launch.
        SecItemDelete(baseQuery() as CFDictionary)
        return nil
      }
      return tokens
    }

    public func save(_ tokens: TokenSet) async throws {
      let data = try JSONEncoder().encode(tokens)
      var attributes: [String: Any] = [kSecValueData as String: data]
      if inDataProtectionKeychain {
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      }
      let status = SecItemUpdate(baseQuery() as CFDictionary, attributes as CFDictionary)
      if status == errSecSuccess { return }
      guard status == errSecItemNotFound else { throw KeychainError(status: status, operation: "update") }
      var item = baseQuery()
      for (key, value) in attributes { item[key] = value }
      let added = SecItemAdd(item as CFDictionary, nil)
      guard added == errSecSuccess else { throw KeychainError(status: added, operation: "add") }
    }

    public func remove() async throws {
      let status = SecItemDelete(baseQuery() as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw KeychainError(status: status, operation: "delete")
      }
    }
  }

  /// A Keychain call failed (`status` is the `OSStatus`; -34018 means the app lacks the keychain
  /// entitlement, -25308 that the device is locked).
  public struct KeychainError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let status: OSStatus
    public let operation: String

    public var errorDescription: String? { description }
    public var description: String {
      let text = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
      return "Keychain \(operation) failed: \(text) (\(status))"
    }
  }
#endif
