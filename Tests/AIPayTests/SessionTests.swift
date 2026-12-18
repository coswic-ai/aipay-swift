import Foundation
import XCTest

@testable import AIPay

/// An authorization server with rotating refresh tokens: every refresh issues `at-N`/`rt-N` and makes
/// the previous refresh token invalid. Also answers the chat API: 401 to any access token but the latest.
final class FakeAuthServer: @unchecked Sendable {
  private let lock = NSLock()
  private var issued = 0
  private var valid: Set<String> = []
  private var validAccess: Set<String> = []
  private(set) var refreshCalls = 0
  private(set) var revoked: [String] = []
  var refreshDelayNanoseconds: UInt64 = 0
  var omitRotatedTokens = false
  var offline = false
  /// How a spent or revoked refresh token is refused.
  var rejection = (status: 400, error: "invalid_grant")
  /// Sign-ins without offline_access: no refresh token.
  var signInWithoutRefresh = false
  /// When set, a code exchange opens `exchanging`, waits for `release`, then answers as URLSession would: with
  /// a cancellation error if its task was cancelled meanwhile.
  var exchangeGate: (exchanging: Latch, release: Latch)?

  private func locked<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  var latestAccessToken: String { locked { "at-\(issued)" } }
  var refreshCount: Int { locked { refreshCalls } }
  var revokedTokens: [String] { locked { revoked } }

  func setOffline(_ value: Bool) { locked { offline = value } }

  /// The access token stops working early (as after a revocation); its refresh token still works.
  func expireAccessToken(_ token: String) { locked { _ = validAccess.remove(token) } }

  private func issue(omitRefresh: Bool) -> String {
    locked {
      issued += 1
      validAccess.insert("at-\(issued)")
      if !omitRefresh { valid.insert("rt-\(issued)") }
      return tokenJSON(access: "at-\(issued)", refresh: omitRefresh ? nil : "rt-\(issued)", id: omitRefresh ? nil : "id-\(issued)")
    }
  }

  private func accessTokenIsValid(_ request: AIPayHTTPRequest) -> Bool {
    let header = request.header("Authorization") ?? ""
    guard header.hasPrefix("Bearer ") else { return false }
    let token = String(header.dropFirst("Bearer ".count))
    return locked { validAccess.contains(token) }
  }

  func handle(_ request: AIPayHTTPRequest) async throws -> AIPayHTTPResponse {
    if locked({ offline }) { throw URLError(.notConnectedToInternet) }
    switch request.url.path {
    case "/oauth2/token":
      let form = request.form
      if form["grant_type"] == "authorization_code" {
        if let gate = locked({ exchangeGate }) {
          await gate.exchanging.open()
          await gate.release.wait()
          try Task.checkCancellation()
        }
        return jsonResponse(200, issue(omitRefresh: signInWithoutRefresh))
      }
      locked { refreshCalls += 1 }
      if refreshDelayNanoseconds > 0 { try? await Task.sleep(nanoseconds: refreshDelayNanoseconds) }
      let token = form["refresh_token"] ?? ""
      let accepted = locked { valid.remove(token) != nil }
      guard accepted else {
        let rejection = locked { self.rejection }
        return jsonResponse(rejection.status, #"{"error":"\#(rejection.error)","error_description":"token inactive"}"#)
      }
      if omitRotatedTokens {
        // The old refresh token stays valid when the server does not rotate it.
        locked { _ = valid.insert(token) }
        return jsonResponse(200, issue(omitRefresh: true))
      }
      return jsonResponse(200, issue(omitRefresh: false))
    case "/oauth2/revoke":
      let token = request.form["token"] ?? ""
      locked {
        revoked.append(token)
        valid.remove(token)
      }
      return jsonResponse(200, "")
    case "/userinfo":
      guard accessTokenIsValid(request) else { return jsonResponse(401, #"{"error":"request_unauthorized"}"#) }
      return jsonResponse(200, #"{"sub":"pairwise-1"}"#)
    case "/v1/chat/completions":
      guard accessTokenIsValid(request) else { return errorResponse(401, "unauthorized") }
      return jsonResponse(200, completionJSON)
    default:
      return jsonResponse(404, "{}")
    }
  }
}

/// Plays the sign-in window: approves at once and redirects with `code` and the request's state.
struct FakeAuthenticator: AIPayWebAuthenticating {
  func authenticate(url: URL, redirectURI: String) async throws -> URL {
    let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
    return URL(string: "\(redirectURI)?code=code-1&state=\(state ?? "")")!
  }
}

/// A token store whose saves wait while the test holds the gate closed.
actor GatedStore: AIPayTokenStore {
  private(set) var tokens: TokenSet?
  private(set) var savesStarted = 0
  private var closed = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func close() { closed = true }
  func open() {
    closed = false
    let all = waiting
    waiting = []
    for continuation in all { continuation.resume() }
  }

  func load() -> TokenSet? { tokens }
  func save(_ tokens: TokenSet) async {
    savesStarted += 1
    if closed { await withCheckedContinuation { waiting.append($0) } }
    self.tokens = tokens
  }
  func remove() { tokens = nil }
}

/// A token store whose saves can fail, and whose content a test can replace (another process).
actor FlakyStore: AIPayTokenStore {
  struct SaveFailed: Error {}
  private(set) var tokens: TokenSet?
  private var failingSaves: Int

  init(failingSaves: Int = 0) { self.failingSaves = failingSaves }

  func load() -> TokenSet? { tokens }
  func save(_ tokens: TokenSet) throws {
    if failingSaves > 0 {
      failingSaves -= 1
      throw SaveFailed()
    }
    self.tokens = tokens
  }
  func remove() { tokens = nil }
  func replace(with tokens: TokenSet?) { self.tokens = tokens }
  func failNextSaves(_ count: Int) { failingSaves = count }
}

/// Lets a transport handler reach the session it serves.
final class SessionHolder: @unchecked Sendable {
  private let lock = NSLock()
  private var value: AIPaySession?

  var session: AIPaySession? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
    set {
      lock.lock()
      value = newValue
      lock.unlock()
    }
  }
}

final class SessionTests: XCTestCase {
  private func makeSession(
    _ server: FakeAuthServer, store: any AIPayTokenStore = InMemoryTokenStore(), clock: TestClock = TestClock()
  ) -> (AIPaySession, MockTransport) {
    let transport = MockTransport { request, _ in try await server.handle(request) }
    let session = AIPaySession(config: testConfig, store: store, transport: transport, now: { clock.now })
    return (session, transport)
  }

  func testSignInSavesTheTokens() async throws {
    let server = FakeAuthServer()
    let store = InMemoryTokenStore()
    let (session, transport) = makeSession(server, store: store)
    let isSignedInBefore = await session.isSignedIn
    XCTAssertFalse(isSignedInBefore)
    let tokens = try await session.signIn(using: FakeAuthenticator())
    XCTAssertEqual(tokens.accessToken, "at-1")
    let isSignedIn = await session.isSignedIn
    XCTAssertTrue(isSignedIn)
    let stored = await store.load()
    XCTAssertEqual(stored?.refreshToken, "rt-1")
    let accessToken = try await session.accessToken()
    XCTAssertEqual(accessToken, "at-1")
    XCTAssertEqual(transport.requests(path: "/oauth2/token").first?.form["code"], "code-1")
  }

  func testCompleteSignInChecksTheFlow() async throws {
    let server = FakeAuthServer()
    let (session, _) = makeSession(server)
    let noFlow = await thrownError {
      try await session.completeSignIn(callbackURL: URL(string: "com.example.aidd:/oauth/callback?code=c&state=s")!)
    }
    XCTAssertEqual((noFlow as? ConnectError)?.kind, .missingFlowState)

    let url = try await session.beginSignIn()
    let state = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value)
    let wrong = await thrownError {
      try await session.completeSignIn(callbackURL: URL(string: "com.example.aidd:/oauth/callback?code=c&state=x")!)
    }
    XCTAssertEqual((wrong as? ConnectError)?.kind, .stateMismatch)

    let callback = URL(string: "com.example.aidd:/oauth/callback?code=c&state=\(state)")!
    _ = try await session.completeSignIn(callbackURL: callback)
    // One code, one exchange: the same callback again finds no sign-in in progress.
    let replayed = await thrownError { try await session.completeSignIn(callbackURL: callback) }
    XCTAssertEqual((replayed as? ConnectError)?.kind, .missingFlowState)
  }

  func testRenewsShortlyBeforeExpiryAndRotates() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, transport) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(839)
    let early = try await session.accessToken()
    XCTAssertEqual(early, "at-1")
    clock.advance(2)  // within a minute of the 900-second expiry
    let renewed = try await session.accessToken()
    XCTAssertEqual(renewed, "at-2")
    XCTAssertEqual(transport.requests(path: "/oauth2/token").last?.form["refresh_token"], "rt-1")
    let stored = await store.load()
    XCTAssertEqual(stored?.refreshToken, "rt-2")
    XCTAssertEqual(stored?.idToken, "id-2")
    XCTAssertEqual(stored?.expiresAt, clock.now.addingTimeInterval(900))
  }

  func testConcurrentRenewalsShareOneRefresh() async throws {
    let server = FakeAuthServer()
    server.refreshDelayNanoseconds = 50_000_000
    let clock = TestClock()
    let (session, _) = makeSession(server, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(3600)
    let tokens = try await withThrowingTaskGroup(of: String.self) { group in
      for _ in 0..<8 { group.addTask { try await session.accessToken() } }
      var all: [String] = []
      for try await token in group { all.append(token) }
      return all
    }
    XCTAssertEqual(Set(tokens), ["at-2"])
    XCTAssertEqual(server.refreshCount, 1)
  }

  func testKeepsTheRefreshAndIdTokenWhenTheServerOmitsThem() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    server.omitRotatedTokens = true
    clock.advance(3600)
    _ = try await session.accessToken()
    let stored = await store.load()
    XCTAssertEqual(stored?.accessToken, "at-2")
    XCTAssertEqual(stored?.refreshToken, "rt-1")
    XCTAssertEqual(stored?.idToken, "id-1")
  }

  func testRejectedRefreshTokenEndsTheSession() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    // Revoked elsewhere (for example the user revoked the app in AI Pay).
    _ = try await server.handle(
      AIPayHTTPRequest(
        method: "POST", url: URL(string: "https://auth.aipay.test/oauth2/revoke")!,
        body: Data("token=rt-1&client_id=client-123".utf8)))
    clock.advance(3600)
    let error = await thrownError { try await session.accessToken() }
    let connectError = try XCTUnwrap(error as? ConnectError)
    XCTAssertEqual(connectError.kind, .signInRequired)
    XCTAssertEqual(connectError.oauthError, "invalid_grant")
    let stored = await store.load()
    XCTAssertNil(stored)
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
    let again = await thrownError { try await session.accessToken() }
    XCTAssertEqual((again as? ConnectError)?.kind, .signInRequired)
    XCTAssertEqual(server.refreshCount, 1)
  }

  func testNetworkFailureWhileRenewingKeepsTheTokens() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let (session, _) = makeSession(server, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(3600)
    server.setOffline(true)
    let error = await thrownError { try await session.accessToken() }
    XCTAssertEqual((error as? AIPayTransportError)?.phase, .connection)
    let isSignedIn = await session.isSignedIn
    XCTAssertTrue(isSignedIn)
    server.setOffline(false)
    let token = try await session.accessToken()
    XCTAssertEqual(token, "at-2")
  }

  func testClientRenewsAfterUnauthorizedAndResendsTheSameKeys() async throws {
    let server = FakeAuthServer()
    let (session, transport) = makeSession(server)
    try await session.signIn(using: FakeAuthenticator())
    server.expireAccessToken("at-1")
    let client = AIPayClient(baseURL: URL(string: "https://api.aipay.test")!, session: session, transport: transport)
    let completion = try await client.chat.completions.create(basicParams)
    XCTAssertEqual(completion.id, "chatcmpl_1")
    let chats = transport.requests(path: "/v1/chat/completions")
    XCTAssertEqual(chats.count, 2)
    XCTAssertEqual(chats[0].header("Authorization"), "Bearer at-1")
    XCTAssertEqual(chats[1].header("Authorization"), "Bearer at-2")
    XCTAssertEqual(chats[0].header("Idempotency-Key"), chats[1].header("Idempotency-Key"))
    XCTAssertEqual(server.refreshCount, 1)
  }

  func testUnauthorizedWithASpentRefreshTokenAsksForSignIn() async throws {
    let server = FakeAuthServer()
    let (session, transport) = makeSession(server)
    try await session.signIn(using: FakeAuthenticator())
    // Someone else used rt-1 (rotation): at-1 still works for the server here, so expire it too.
    _ = try await AIPayConnect.refreshAccessToken(testConfig, refreshToken: "rt-1", transport: transport)
    server.expireAccessToken("at-1")
    let client = AIPayClient(baseURL: URL(string: "https://api.aipay.test")!, session: session, transport: transport)
    let error = await thrownError { try await client.chat.completions.create(basicParams) }
    XCTAssertEqual((error as? ConnectError)?.kind, .signInRequired)
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
  }

  func testUnauthorizedAfterAnotherRequestRenewedUsesTheNewerToken() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let (session, _) = makeSession(server, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(3600)
    _ = try await session.accessToken()  // renewed to at-2
    let fresh = try await session.refreshAfterUnauthorized(rejectedAccessToken: "at-1")
    XCTAssertEqual(fresh, "at-2")
    XCTAssertEqual(server.refreshCount, 1)
  }

  func testUserInfoRenewsOnceAfterUnauthorized() async throws {
    let server = FakeAuthServer()
    let (session, transport) = makeSession(server)
    try await session.signIn(using: FakeAuthenticator())
    server.expireAccessToken("at-1")
    let info = try await session.userInfo()
    XCTAssertEqual(info.sub, "pairwise-1")
    let calls = transport.requests(path: "/userinfo")
    XCTAssertEqual(calls.map { $0.header("Authorization") }, ["Bearer at-1", "Bearer at-2"])
  }

  func testSignOutForgetsLocallyThenRevokes() async throws {
    let server = FakeAuthServer()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store)
    try await session.signIn(using: FakeAuthenticator())
    let revoked = await session.signOut()
    XCTAssertTrue(revoked)
    XCTAssertEqual(server.revokedTokens, ["rt-1", "at-1"])
    let stored = await store.load()
    XCTAssertNil(stored)
    let error = await thrownError { try await session.accessToken() }
    XCTAssertEqual((error as? ConnectError)?.kind, .signInRequired)
  }

  func testSignOutOfflineStillForgets() async throws {
    let server = FakeAuthServer()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store)
    try await session.signIn(using: FakeAuthenticator())
    server.setOffline(true)
    let revoked = await session.signOut()
    XCTAssertFalse(revoked)
    let stored = await store.load()
    XCTAssertNil(stored)
  }

  func testSignOutDuringARenewalNeverBringsTheTokensBack() async throws {
    let server = FakeAuthServer()
    server.refreshDelayNanoseconds = 200_000_000
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(3600)
    let renewal = Task { try await session.accessToken() }
    try await Task.sleep(nanoseconds: 50_000_000)
    await session.signOut()
    let result = await renewal.result
    XCTAssertThrowsError(try result.get()) { error in
      XCTAssertEqual((error as? ConnectError)?.kind, .signInRequired)
    }
    let stored = await store.load()
    XCTAssertNil(stored)
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
  }

  func testCancelledCallerDoesNotLoseTheRotatedToken() async throws {
    let server = FakeAuthServer()
    server.refreshDelayNanoseconds = 200_000_000
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(3600)
    let caller = Task { try await session.accessToken() }
    try await Task.sleep(nanoseconds: 50_000_000)
    caller.cancel()
    _ = await caller.result
    // The refresh runs to the end on its own and its rotated token is kept.
    let token = try await session.accessToken()
    XCTAssertEqual(token, "at-2")
    let stored = await store.load()
    XCTAssertEqual(stored?.refreshToken, "rt-2")
    XCTAssertEqual(server.refreshCount, 1)
  }

  func testSignInFinishesWhenTheCallerIsCancelledDuringTheExchange() async throws {
    // A screen closed while the code is being exchanged: the code is spent, the sign-in must not be lost.
    let server = FakeAuthServer()
    let gate = (exchanging: Latch(), release: Latch())
    server.exchangeGate = gate
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store)
    let url = try await session.beginSignIn()
    let callback = try await FakeAuthenticator().authenticate(url: url, redirectURI: testConfig.redirectURI)
    let caller = Task { try await session.completeSignIn(callbackURL: callback) }
    await gate.exchanging.wait()
    caller.cancel()
    await gate.release.open()
    _ = await caller.result
    let stored = await store.load()
    XCTAssertEqual(stored?.accessToken, "at-1")
    let token = try await session.accessToken()
    XCTAssertEqual(token, "at-1")
  }

  func testSignOutWhileTheCodeIsExchangedDropsTheSignIn() async throws {
    // The user signs out while the code is being exchanged: the sign-out stands, and the tokens the exchange
    // bought are revoked instead of kept.
    let server = FakeAuthServer()
    let gate = (exchanging: Latch(), release: Latch())
    server.exchangeGate = gate
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store)
    let url = try await session.beginSignIn()
    let callback = try await FakeAuthenticator().authenticate(url: url, redirectURI: testConfig.redirectURI)
    let signIn = Task { try await session.completeSignIn(callbackURL: callback) }
    await gate.exchanging.wait()
    let revokedNow = await session.signOut()
    XCTAssertFalse(revokedNow, "nothing to revoke yet")
    await gate.release.open()
    let error = await thrownError { try await signIn.value }
    XCTAssertEqual((error as? ConnectError)?.kind, .signInRequired)
    let stored = await store.load()
    XCTAssertNil(stored)
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
    XCTAssertEqual(server.revokedTokens, ["rt-1", "at-1"])
    // A sign-in after that works as usual.
    server.exchangeGate = nil
    let again = try await session.signIn(using: FakeAuthenticator())
    XCTAssertEqual(again.accessToken, "at-2")
  }

  func testSaveFailureKeepsTokensInMemoryAndRetries() async throws {
    let server = FakeAuthServer()
    let store = FlakyStore(failingSaves: 1)
    let (session, _) = makeSession(server, store: store)
    try await session.signIn(using: FakeAuthenticator())
    let failure = await session.lastPersistenceError
    XCTAssertTrue(failure is FlakyStore.SaveFailed)
    let token = try await session.accessToken()  // usable from memory; saving is tried again
    XCTAssertEqual(token, "at-1")
    let cleared = await session.lastPersistenceError
    XCTAssertNil(cleared)
    let stored = await store.tokens
    XCTAssertEqual(stored?.refreshToken, "rt-1")
  }

  func testUnsavedNewerTokensAreNotReplacedByOlderStoredOnes() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = FlakyStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())  // saved: rt-1
    await store.failNextSaves(100)
    clock.advance(3600)
    let second = try await session.accessToken()  // renewed to rt-2, which cannot be saved
    XCTAssertEqual(second, "at-2")
    clock.advance(3600)
    // The store still holds the spent rt-1: the session must renew with its own rt-2.
    let third = try await session.accessToken()
    XCTAssertEqual(third, "at-3")
    XCTAssertEqual(server.refreshCount, 2)
    let failure = await session.lastPersistenceError
    XCTAssertNotNil(failure)
  }

  func testInactiveRefreshTokenEndsTheSessionToo() async throws {
    // Hydra refuses a refresh token that was already used or revoked with 401 token_inactive.
    for rejection in [(401, "token_inactive"), (400, "invalid_grant")] {
      let server = FakeAuthServer()
      server.rejection = (status: rejection.0, error: rejection.1)
      let clock = TestClock()
      let store = InMemoryTokenStore()
      let (session, transport) = makeSession(server, store: store, clock: clock)
      try await session.signIn(using: FakeAuthenticator())
      _ = try await AIPayConnect.refreshAccessToken(testConfig, refreshToken: "rt-1", transport: transport)
      clock.advance(3600)
      let error = await thrownError { try await session.accessToken() }
      XCTAssertEqual((error as? ConnectError)?.kind, .signInRequired, rejection.1)
      XCTAssertEqual((error as? ConnectError)?.oauthError, rejection.1)
      let stored = await store.load()
      XCTAssertNil(stored, rejection.1)
      let isSignedIn = await session.isSignedIn
      XCTAssertFalse(isSignedIn, rejection.1)
    }
  }

  func testOtherTokenEndpointErrorsKeepTheTokens() async throws {
    // invalid_client is also how the server reports a client lookup that failed (its database unavailable
    // for a moment): ending the session on it, or on any 401, would sign everyone out.
    let rejections = [
      (400, "invalid_request"), (401, "invalid_client"), (400, "unauthorized_client"), (401, "request_unauthorized"),
      (500, "server_error"),
    ]
    for rejection in rejections {
      let server = FakeAuthServer()
      server.rejection = (status: rejection.0, error: rejection.1)
      let clock = TestClock()
      let store = InMemoryTokenStore()
      let (session, transport) = makeSession(server, store: store, clock: clock)
      try await session.signIn(using: FakeAuthenticator())
      _ = try await AIPayConnect.refreshAccessToken(testConfig, refreshToken: "rt-1", transport: transport)
      clock.advance(3600)
      let error = await thrownError { try await session.accessToken() }
      XCTAssertEqual((error as? ConnectError)?.kind, .tokenEndpoint, rejection.1)
      XCTAssertEqual((error as? ConnectError)?.status, rejection.0, rejection.1)
      let isSignedIn = await session.isSignedIn
      XCTAssertTrue(isSignedIn, rejection.1)
      let stored = await store.load()
      XCTAssertEqual(stored?.refreshToken, "rt-1", rejection.1)
    }
  }

  func testExpiredTokensWithoutARefreshTokenAreSignedOut() async throws {
    let server = FakeAuthServer()
    server.signInWithoutRefresh = true
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    clock.advance(870)  // inside the last minute: still valid, and nothing to renew it with
    let token = try await session.accessToken()
    XCTAssertEqual(token, "at-1")
    clock.advance(60)  // expired
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
    let stored = await store.load()
    XCTAssertNil(stored)
    let error = await thrownError { try await session.accessToken() }
    XCTAssertEqual((error as? ConnectError)?.kind, .signInRequired)
    XCTAssertEqual(server.refreshCount, 0)
  }

  func testUnauthorizedWithoutARefreshTokenKeepsTheTokensUntilTheyExpire() async throws {
    // The API also answers 401 while it cannot check tokens (an outage on its side): no sign-out on a 401.
    let server = FakeAuthServer()
    server.signInWithoutRefresh = true
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, transport) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    server.expireAccessToken("at-1")
    let client = AIPayClient(baseURL: URL(string: "https://api.aipay.test")!, session: session, transport: transport)
    let error = await thrownError { try await client.chat.completions.create(basicParams) }
    XCTAssertEqual((error as? AIPayApiError)?.status, 401)
    XCTAssertNotNil(requestKeysOf(try XCTUnwrap(error)))
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
    let isSignedIn = await session.isSignedIn
    XCTAssertTrue(isSignedIn)
    let stored = await store.load()
    XCTAssertEqual(stored?.accessToken, "at-1")
    clock.advance(901)
    let isSignedInAfterExpiry = await session.isSignedIn
    XCTAssertFalse(isSignedInAfterExpiry)
    let storedAfterExpiry = await store.load()
    XCTAssertNil(storedAfterExpiry)
  }

  func testRenewalFailureInTheLastMinuteUsesTheTokenUntilItExpires() async throws {
    // A renewal shortly before expiry fails for now (here 401 invalid_client, as while the server cannot look the
    // client up): the access token still serves until it expires.
    let server = FakeAuthServer()
    server.rejection = (status: 401, error: "invalid_client")
    let clock = TestClock()
    let store = InMemoryTokenStore()
    let (session, transport) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    _ = try await AIPayConnect.refreshAccessToken(testConfig, refreshToken: "rt-1", transport: transport)
    clock.advance(870)  // inside the last minute
    let token = try await session.accessToken()
    XCTAssertEqual(token, "at-1")
    XCTAssertEqual(server.refreshCount, 2, "the session tried to renew")
    clock.advance(31)  // expired
    let error = await thrownError { try await session.accessToken() }
    XCTAssertEqual((error as? ConnectError)?.kind, .tokenEndpoint)
    let stored = await store.load()
    XCTAssertEqual(stored?.refreshToken, "rt-1")
  }

  func testUnauthorizedFromAnEarlierSignInIsNeverSentWithTheNewToken() async throws {
    // A request under way while the user signs out and in again (perhaps as someone else) is refused with the old
    // token: it is not sent again with the new sign-in's token, which would run and charge it on that account.
    let server = FakeAuthServer()
    let holder = SessionHolder()
    let transport = MockTransport { request, _ in
      if request.url.path == "/v1/chat/completions", request.header("Authorization") == "Bearer at-1",
        let session = holder.session
      {
        await session.signOut()
        try await session.signIn(using: FakeAuthenticator())
        return errorResponse(401, "unauthorized")
      }
      return try await server.handle(request)
    }
    let session = AIPaySession(config: testConfig, store: InMemoryTokenStore(), transport: transport, now: { Date() })
    holder.session = session
    try await session.signIn(using: FakeAuthenticator())
    let client = AIPayClient(baseURL: URL(string: "https://api.aipay.test")!, session: session, transport: transport)
    let error = await thrownError { try await client.chat.completions.create(basicParams) }
    XCTAssertEqual((error as? AIPayApiError)?.status, 401, "\(String(describing: error))")
    XCTAssertNotNil(requestKeysOf(try XCTUnwrap(error)))
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").map { $0.header("Authorization") }, ["Bearer at-1"])
    XCTAssertEqual(server.refreshCount, 0)
    let current = try await session.currentTokenSet()
    XCTAssertEqual(current?.accessToken, "at-2")
  }

  func testUnauthorizedWithNoRefreshTokenAndNoExpiryEndsTheSession() async throws {
    // Nothing else would ever end tokens of unknown expiry (a custom store may load such a set): the 401 does.
    let server = FakeAuthServer()
    let store = InMemoryTokenStore(
      TokenSet(
        accessToken: "at-x", refreshToken: nil, idToken: nil, expiresInSeconds: 0, scope: "openid ai.chat.create",
        tokenType: "bearer", expiresAt: nil))
    let (session, _) = makeSession(server, store: store)
    let fresh = try await session.refreshAfterUnauthorized(rejectedAccessToken: "at-x")
    XCTAssertNil(fresh)
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
    let stored = await store.load()
    XCTAssertNil(stored)
  }

  func testSignOutWaitsForASaveInProgress() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = GatedStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    await store.close()
    clock.advance(3600)
    let renewal = Task { try await session.accessToken() }
    // The renewal's save has started and waits at the gate.
    while await store.savesStarted < 2 { try await Task.sleep(nanoseconds: 2_000_000) }
    let signOut = Task { await session.signOut() }
    try await Task.sleep(nanoseconds: 50_000_000)
    let storedWhileHeld = await store.tokens
    XCTAssertEqual(storedWhileHeld?.accessToken, "at-1", "the sign-out waits for the renewal's save")
    await store.open()
    _ = await signOut.value
    _ = await renewal.result
    // The sign-out's delete ran after the renewal's save, never before it.
    let stored = await store.tokens
    XCTAssertNil(stored)
    let isSignedIn = await session.isSignedIn
    XCTAssertFalse(isSignedIn)
    XCTAssertTrue(server.revokedTokens.contains("rt-2"))
  }

  func testSignInWaitsForASaveInProgress() async throws {
    // A renewal of the previous user's tokens finishing during a new sign-in must not overwrite it.
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = GatedStore()
    let (session, _) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    await store.close()
    clock.advance(3600)
    let renewal = Task { try await session.accessToken() }
    while await store.savesStarted < 2 { try await Task.sleep(nanoseconds: 2_000_000) }
    let signIn = Task { try await session.signIn(using: FakeAuthenticator()) }
    try await Task.sleep(nanoseconds: 50_000_000)
    let savesWhileHeld = await store.savesStarted
    XCTAssertEqual(savesWhileHeld, 2, "the sign-in waits for the renewal's save")
    await store.open()
    let signedIn = try await signIn.value
    _ = await renewal.result
    XCTAssertEqual(signedIn.accessToken, "at-3")
    let stored = await store.tokens
    XCTAssertEqual(stored?.accessToken, "at-3")
    let current = try await session.accessToken()
    XCTAssertEqual(current, "at-3")
  }

  func testAdoptsTokensAnotherProcessRenewed() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let store = FlakyStore()
    let (session, transport) = makeSession(server, store: store, clock: clock)
    try await session.signIn(using: FakeAuthenticator())
    // An app extension sharing the keychain item renewed: rt-1 is spent, rt-2 is in the store.
    let renewed = try await AIPayConnect.refreshAccessToken(
      testConfig, refreshToken: "rt-1", transport: transport, now: clock.now.addingTimeInterval(3000))
    await store.replace(with: renewed)
    clock.advance(3600 - 900)  // the session's own token is past its expiry; the stored one is fresh
    let refreshesBefore = server.refreshCount
    let token = try await session.accessToken()
    XCTAssertEqual(token, "at-2")
    XCTAssertEqual(server.refreshCount, refreshesBefore, "no refresh with the spent token")
  }

  func testLoadsSavedTokensAtStart() async throws {
    let server = FakeAuthServer()
    let clock = TestClock()
    let saved = TokenSet(
      accessToken: "saved-at", refreshToken: "saved-rt", idToken: nil, expiresInSeconds: 900, scope: "openid",
      tokenType: "bearer", expiresAt: clock.now.addingTimeInterval(600))
    let (session, transport) = makeSession(server, store: InMemoryTokenStore(saved), clock: clock)
    let token = try await session.accessToken()
    XCTAssertEqual(token, "saved-at")
    XCTAssertTrue(transport.requests.isEmpty)
    let current = try await session.currentTokenSet()
    XCTAssertEqual(current, saved)
  }

  func testTokenSetRoundTripsThroughJSON() throws {
    let tokens = TokenSet(
      accessToken: "a", refreshToken: "r", idToken: nil, expiresInSeconds: 900, scope: "openid",
      tokenType: "bearer", expiresAt: Date(timeIntervalSince1970: 1_800_000_000))
    let data = try JSONEncoder().encode(tokens)
    XCTAssertEqual(try JSONDecoder().decode(TokenSet.self, from: data), tokens)
  }
}
