import Foundation

/// Shows the authorization page to the user and returns the URL the server redirected back to.
/// `AIPayWebAuthenticator` (iOS, macOS) does it with `ASWebAuthenticationSession`.
public protocol AIPayWebAuthenticating: Sendable {
  /// - Parameters:
  ///   - url: the authorization URL to open.
  ///   - redirectURI: the configured redirect URI; the returned URL must be a redirect to it.
  func authenticate(url: URL, redirectURI: String) async throws -> URL
}

/// One user's sign-in on this device: signs in, keeps the tokens in the token store (the Keychain by
/// default on Apple platforms) and renews the access token before it expires and after a 401.
///
/// Pass it to `AIPayClient(baseURL:session:)`; one session per app (per client_id) is enough, and only
/// one process should use it (two processes renewing the same refresh token at once end the session).
/// Renewals are single-flight: concurrent requests share one refresh, which matters because every
/// refresh invalidates the previous refresh token.
///
/// Errors: `ConnectError` with `kind == .signInRequired` means there is nothing to renew with (never
/// signed in, signed out, the access token expired without a refresh token, or the token endpoint refused
/// the refresh token with `invalid_grant` or `token_inactive`): call `signIn` again. Any other renewal
/// failure keeps the tokens: no network (`AIPayTransportError`) or another token endpoint error
/// (`.tokenEndpoint`, such as a 401 `invalid_client` or a 5xx while the server is unwell). The access token
/// in use still serves until it expires, and the next call tries again.
///
/// The code exchange of a sign-in and the save that follows finish even when the calling task is cancelled
/// meanwhile (the code is spent once sent). A sign-in whose code was being exchanged during a `signOut()` is
/// dropped (`completeSignIn` throws `.signInRequired`) rather than undoing the sign-out.
public actor AIPaySession: AIPayAccessTokenProvider {
  public nonisolated let config: ConnectConfig
  private let store: any AIPayTokenStore
  private let transport: (any AIPayHTTPTransport)?
  private let now: @Sendable () -> Date

  /// Renew this long before the access token expires.
  static let refreshLeeway: TimeInterval = 60

  /// Token endpoint errors after which the refresh token can never work again: expired, revoked or not
  /// found (`invalid_grant`), or already used or revoked (`token_inactive`). Not `invalid_client` nor any
  /// other 401: the authorization server also reports a failed client lookup (its database unavailable for
  /// a moment) that way, and ending every session then would sign every user out.
  static let sessionEndingErrors: Set<String> = ["invalid_grant", "token_inactive"]

  private var tokens: TokenSet?
  private var loaded = false
  private var unsaved = false
  private var pending: ConnectURL?
  private var refreshTask: Task<TokenSet, any Error>?
  private var refreshID = 0
  /// Bumped by every sign-in and sign-out: a renewal that started before one is discarded.
  private var generation = 0
  /// Bumped by every sign-out only: a code exchange that was in flight during one is dropped.
  private var signOuts = 0
  /// Access tokens this sign-in renewed away (the latest few). A request refused with one of them may be sent
  /// again with the current token; one refused with a token of an earlier sign-in never is: the user signed
  /// out since, perhaps in again as someone else.
  private var replacedAccessTokens: [String] = []

  /// Store reads and writes run one at a time, each together with the state change it reflects. The
  /// actor alone does not order them: it runs other calls while one waits for the store, so a sign-out's
  /// delete could otherwise land before a renewal's save and leave the tokens on disk.
  private var storeBusy = false
  private var storeWaiters: [CheckedContinuation<Void, Never>] = []

  /// The last error from saving to the token store, or nil after a successful save. The tokens stay in
  /// memory and saving is tried again on the next use.
  public private(set) var lastPersistenceError: (any Error)?

  /// - Parameters:
  ///   - store: where the tokens are kept. Default: the Keychain (`KeychainTokenStore` with the
  ///     client_id as account) on Apple platforms, memory elsewhere.
  ///   - transport: the HTTP transport for the authorization server (default `URLSessionTransport.shared`).
  public init(config: ConnectConfig, store: (any AIPayTokenStore)? = nil, transport: (any AIPayHTTPTransport)? = nil) {
    self.init(config: config, store: store, transport: transport, now: { Date() })
  }

  init(
    config: ConnectConfig, store: (any AIPayTokenStore)?, transport: (any AIPayHTTPTransport)?,
    now: @escaping @Sendable () -> Date
  ) {
    self.config = config
    #if canImport(Security)
      self.store = store ?? KeychainTokenStore(account: config.clientId)
    #else
      self.store = store ?? InMemoryTokenStore()
    #endif
    self.transport = transport
    self.now = now
  }

  // MARK: - Signing in

  /// Signs the user in through `authenticator` (on iOS and macOS: `AIPayWebAuthenticator()`), exchanges
  /// the code and saves the tokens. Returns the tokens; the granted scopes may be fewer than requested.
  @discardableResult
  public func signIn(using authenticator: any AIPayWebAuthenticating) async throws -> TokenSet {
    let request = try beginSignIn()
    let callback = try await authenticator.authenticate(url: request, redirectURI: config.redirectURI)
    return try await completeSignIn(callbackURL: callback)
  }

  /// Step one of a sign-in you drive yourself: the authorization URL to open. Starting again replaces
  /// the sign-in in progress (its callback is then refused).
  public func beginSignIn() throws -> URL {
    let request = try AIPayConnect.createConnectURL(config)
    pending = request
    return request.url
  }

  /// Step two: checks the callback URL (error, state, code), exchanges the code and saves the tokens. The
  /// exchange and the save finish even when the calling task is cancelled meanwhile: the code is spent once
  /// sent. If `signOut()` runs while the code is exchanged, the new tokens are revoked instead of kept and this
  /// throws `ConnectError` `.signInRequired`.
  @discardableResult
  public func completeSignIn(callbackURL: URL) async throws -> TokenSet {
    let saved = pending
    let code = try AIPayConnect.checkCallback(config, callbackURL: callbackURL, saved: saved)
    pending = nil  // one code, one exchange
    let codeVerifier = saved!.codeVerifier
    let signOutsBefore = signOuts
    // An unstructured task: the caller's cancellation does not reach it.
    let exchange = Task { () async throws -> TokenSet in
      try await self.finishSignIn(code: code, codeVerifier: codeVerifier, signOutsBefore: signOutsBefore)
    }
    return try await exchange.value
  }

  private func finishSignIn(code: String, codeVerifier: String, signOutsBefore: Int) async throws -> TokenSet {
    let issuedAt = now()
    var fresh = try await AIPayConnect.exchangeCode(config, code: code, codeVerifier: codeVerifier, transport: transport)
    fresh.expiresAt = fresh.expiresInSeconds > 0 ? issuedAt.addingTimeInterval(TimeInterval(fresh.expiresInSeconds)) : nil
    let signedIn = fresh
    await lockStore()
    // Signed out meanwhile: the sign-out stands (the user asked for it last).
    let kept = signOuts == signOutsBefore
    if kept {
      generation += 1
      refreshTask = nil
      replacedAccessTokens = []
      tokens = signedIn
      loaded = true
      await persistLocked(signedIn)
    }
    unlockStore()
    guard kept else {
      await revokeQuietly(signedIn)
      throw ConnectError(.signInRequired, "signed out before the sign-in completed (sign in again)")
    }
    return signedIn
  }

  /// Whether there are tokens to use (it does not check them with the server).
  public var isSignedIn: Bool {
    get async { (try? await currentTokens()) != nil }
  }

  /// The tokens in use, or nil when signed out. Never log them.
  public func currentTokenSet() async throws -> TokenSet? {
    try await currentTokens()
  }

  /// Signs out: forgets the tokens on this device, then asks the authorization server to revoke them
  /// (best effort). Returns whether the server confirmed. The user's grant to your app stays; they can
  /// revoke it in AI Pay.
  @discardableResult
  public func signOut() async -> Bool {
    await lockStore()
    let current = (try? await currentTokensLocked()) ?? tokens
    signOuts += 1
    pending = nil
    await endSessionLocked()
    unlockStore()
    guard let current else { return false }
    return await revokeQuietly(current)
  }

  /// Asks the authorization server to revoke `tokens` (best effort); whether it confirmed.
  @discardableResult
  private func revokeQuietly(_ tokens: TokenSet) async -> Bool {
    var revoked = false
    for token in [tokens.refreshToken, tokens.accessToken].compactMap({ $0 }) {
      do {
        try await AIPayConnect.revokeToken(config, token: token, transport: transport)
        revoked = true
      } catch {
        // Offline or refused: the tokens are already gone from this device.
      }
    }
    return revoked
  }

  // MARK: - Access tokens

  /// A valid access token, renewed first when it expires within a minute.
  public func accessToken() async throws -> String {
    guard let current = try await currentTokens() else { throw Self.signInRequired() }
    guard current.refreshToken != nil, let expiresAt = current.expiresAt,
      now() >= expiresAt.addingTimeInterval(-Self.refreshLeeway)
    else { return current.accessToken }
    do {
      return try await renew(rejected: nil).accessToken
    } catch let error as ConnectError where error.kind == .signInRequired {
      throw error
    } catch {
      // The renewal failed for now (no network, the server unwell): the token in use may have a moment left.
      // Read the tokens again (a sign-out or a sign-in may have happened meanwhile) and use them until they expire.
      if let latest = try await currentTokens(), latest.expiresAt.map({ now() < $0 }) ?? true {
        return latest.accessToken
      }
      throw error
    }
  }

  /// After a 401: a newer access token of the same sign-in to send the request again with, or nil when there is
  /// none (nothing to renew with, or the user signed out since the refused token was in use: a request is never
  /// sent again with the token of another sign-in).
  public func refreshAfterUnauthorized(rejectedAccessToken: String) async throws -> String? {
    await lockStore()
    let current: TokenSet?
    do {
      current = try await currentTokensLocked()
    } catch {
      unlockStore()
      throw error
    }
    let startedIn = generation
    let renewedAway = replacedAccessTokens.contains(rejectedAccessToken)
    unlockStore()
    guard let current else { return nil }
    // Another request of this sign-in renewed already: use its token.
    if current.accessToken != rejectedAccessToken { return renewedAway ? current.accessToken : nil }
    guard current.refreshToken != nil else {
      // Nothing to renew with. The tokens stay: the API also answers 401 while it cannot check tokens (an
      // outage on its side), and they end at their expiry anyway. Without a known expiry nothing would end
      // them: then the 401 does.
      if current.expiresAt == nil {
        await lockStore()
        if generation == startedIn { await endSessionLocked() }
        unlockStore()
      }
      return nil
    }
    let renewed = try await renew(rejected: rejectedAccessToken)
    // A sign-out and a new sign-in just before the renewal started: those tokens are not this request's.
    return generation == startedIn ? renewed.accessToken : nil
  }

  /// The user's identity (userinfo), renewing the token once after a 401.
  public func userInfo() async throws -> AIPayUserInfo {
    let token = try await accessToken()
    do {
      return try await AIPayConnect.getUserInfo(config, accessToken: token, transport: transport)
    } catch let error as ConnectError where error.kind == .userInfoEndpoint && error.status == 401 {
      guard let fresh = try await refreshAfterUnauthorized(rejectedAccessToken: token) else { throw error }
      return try await AIPayConnect.getUserInfo(config, accessToken: fresh, transport: transport)
    }
  }

  // MARK: - Internals (the "Locked" functions run between lockStore and unlockStore)

  private func lockStore() async {
    if !storeBusy {
      storeBusy = true
      return
    }
    // unlockStore hands the lock over to the first waiter.
    await withCheckedContinuation { storeWaiters.append($0) }
  }

  private func unlockStore() {
    if storeWaiters.isEmpty {
      storeBusy = false
    } else {
      storeWaiters.removeFirst().resume()
    }
  }

  private func currentTokens() async throws -> TokenSet? {
    await lockStore()
    defer { unlockStore() }
    return try await currentTokensLocked()
  }

  private func currentTokensLocked() async throws -> TokenSet? {
    if !loaded {
      tokens = try await store.load()
      loaded = true
    }
    guard let current = tokens else { return nil }
    if current.refreshToken == nil, let expiresAt = current.expiresAt, now() >= expiresAt {
      // Expired, and nothing can renew it: signed out.
      await endSessionLocked()
      return nil
    }
    if unsaved { await persistLocked(current) }
    return current
  }

  /// Forgets the tokens, here and in the store; a renewal in progress is discarded.
  private func endSessionLocked() async {
    generation += 1
    refreshTask = nil
    replacedAccessTokens = []
    tokens = nil
    loaded = true
    unsaved = false
    do {
      try await store.remove()
      lastPersistenceError = nil
    } catch {
      lastPersistenceError = error
    }
  }

  /// Single-flight renewal. The refresh runs in its own task so a cancelled caller cannot drop the
  /// rotated refresh token the server already issued.
  private func renew(rejected: String?) async throws -> TokenSet {
    if let refreshTask { return try await refreshTask.value }
    refreshID += 1
    let id = refreshID
    let task = Task { () async throws -> TokenSet in
      // Only this renewal's own slot: a sign-out may have cleared it and a newer renewal taken it.
      defer { if self.refreshID == id { self.refreshTask = nil } }
      return try await self.performRefresh(rejected: rejected)
    }
    refreshTask = task
    return try await task.value
  }

  private func performRefresh(rejected: String?) async throws -> TokenSet {
    await lockStore()
    let startedIn = generation
    guard var current = tokens else {
      unlockStore()
      throw Self.signInRequired()
    }
    // Another process using this keychain item may have renewed already: its refresh token replaced
    // ours, which the server now refuses. (Not when our own newer tokens are still waiting to be saved:
    // then the stored ones are the older.)
    if !unsaved, let stored = try? await store.load(), let storedRefresh = stored.refreshToken,
      storedRefresh != current.refreshToken
    {
      noteReplacedLocked(current.accessToken, by: stored.accessToken)
      tokens = stored
      current = stored
      if stored.accessToken != rejected,
        stored.expiresAt.map({ now() < $0.addingTimeInterval(-Self.refreshLeeway) }) ?? true
      {
        unlockStore()
        return stored
      }
    }
    unlockStore()
    guard let refreshToken = current.refreshToken else { throw Self.signInRequired() }
    let issuedAt = now()
    var fresh: TokenSet
    do {
      fresh = try await AIPayConnect.refreshAccessToken(
        config, refreshToken: refreshToken, transport: transport, now: issuedAt)
    } catch let error as ConnectError where Self.endsSession(error) {
      // Expired, revoked or already used: only a new sign-in helps.
      await lockStore()
      if generation == startedIn { await endSessionLocked() }
      unlockStore()
      throw ConnectError(
        .signInRequired, "the session ended (the refresh token was rejected); sign in again",
        status: error.status, body: error.body, oauthError: error.oauthError)
    }
    if fresh.refreshToken == nil { fresh.refreshToken = refreshToken }
    if fresh.idToken == nil { fresh.idToken = current.idToken }
    let renewed = fresh
    await lockStore()
    defer { unlockStore() }
    // Signed out (or in again) meanwhile: never bring these tokens back.
    guard generation == startedIn else { throw Self.signInRequired() }
    noteReplacedLocked(current.accessToken, by: renewed.accessToken)
    tokens = renewed
    await persistLocked(renewed)
    return renewed
  }

  /// Remembers an access token this sign-in renewed away (the latest eight).
  private func noteReplacedLocked(_ old: String, by new: String) {
    guard old != new else { return }
    replacedAccessTokens.append(old)
    if replacedAccessTokens.count > 8 { replacedAccessTokens.removeFirst(replacedAccessTokens.count - 8) }
  }

  static func endsSession(_ error: ConnectError) -> Bool {
    guard error.kind == .tokenEndpoint, let code = error.oauthError else { return false }
    return sessionEndingErrors.contains(code)
  }

  private func persistLocked(_ tokens: TokenSet) async {
    do {
      try await store.save(tokens)
      unsaved = false
      lastPersistenceError = nil
    } catch {
      unsaved = true
      lastPersistenceError = error
    }
  }

  private static func signInRequired() -> ConnectError {
    ConnectError(.signInRequired, "not signed in to AI Pay (sign in first)")
  }
}
