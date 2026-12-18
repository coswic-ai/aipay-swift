import Foundation
import XCTest

@testable import AIPay

let testConfig = ConnectConfig(
  authOrigin: URL(string: "https://auth.aipay.test")!, clientId: "client-123",
  redirectURI: "com.example.aidd:/oauth/callback")

/// The token endpoint's JSON.
func tokenJSON(access: String, refresh: String? = nil, id: String? = nil, expiresIn: Int = 900) -> String {
  var fields = [#""access_token":"\#(access)""#, #""token_type":"bearer""#, #""expires_in":\#(expiresIn)"#]
  fields.append(#""scope":"openid email ai.chat.create wallet.charge offline_access""#)
  if let refresh { fields.append(#""refresh_token":"\#(refresh)""#) }
  if let id { fields.append(#""id_token":"\#(id)""#) }
  return "{\(fields.joined(separator: ","))}"
}

final class ConnectTests: XCTestCase {
  // MARK: - Authorization URL

  func testConnectURLCarriesPKCEStateAndEveryParameter() throws {
    let request = try AIPayConnect.createConnectURL(testConfig)
    let components = try XCTUnwrap(URLComponents(url: request.url, resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.scheme, "https")
    XCTAssertEqual(components.host, "auth.aipay.test")
    XCTAssertEqual(components.path, "/oauth2/auth")
    var items: [String: String] = [:]
    for item in components.queryItems ?? [] { items[item.name] = item.value }
    XCTAssertEqual(items["client_id"], "client-123")
    XCTAssertEqual(items["response_type"], "code")
    XCTAssertEqual(items["scope"], "openid email ai.chat.create wallet.charge offline_access")
    XCTAssertEqual(items["redirect_uri"], "com.example.aidd:/oauth/callback")
    XCTAssertEqual(items["code_challenge_method"], "S256")
    XCTAssertEqual(items["audience"], "aipay-api")
    XCTAssertEqual(items["state"], request.state)
    XCTAssertEqual(items["code_challenge"], AIPayCrypto.codeChallenge(for: request.codeVerifier))
    XCTAssertEqual(request.codeVerifier.count, 43)
    XCTAssertEqual(request.state.count, 22)
    // Spaces as %20 and the redirect URI's ':' and '/' escaped: one reading for every server.
    let query = try XCTUnwrap(components.percentEncodedQuery)
    XCTAssertTrue(query.contains("scope=openid%20email%20ai.chat.create%20wallet.charge%20offline_access"), query)
    XCTAssertTrue(query.contains("redirect_uri=com.example.aidd%3A%2Foauth%2Fcallback"), query)

    let again = try AIPayConnect.createConnectURL(testConfig)
    XCTAssertNotEqual(again.state, request.state)
    XCTAssertNotEqual(again.codeVerifier, request.codeVerifier)
  }

  func testAuthOriginPathIsReplacedAndInsecureOriginsRefused() throws {
    var config = testConfig
    config.authOrigin = URL(string: "https://auth.aipay.test/some/path?x=1")!
    XCTAssertEqual(try AIPayConnect.createConnectURL(config).url.path, "/oauth2/auth")

    config.authOrigin = URL(string: "http://127.0.0.1:4444")!
    XCTAssertEqual(try AIPayConnect.createConnectURL(config).url.port, 4444)

    config.authOrigin = URL(string: "http://auth.aipay.test")!
    XCTAssertThrowsError(try AIPayConnect.createConnectURL(config)) { error in
      XCTAssertEqual((error as? ConnectError)?.kind, .configuration)
    }
  }

  func testSignInOnlyScopes() throws {
    var config = testConfig
    config.scopes = ["openid", "email"]
    let url = try AIPayConnect.createConnectURL(config).url
    XCTAssertTrue(url.absoluteString.contains("scope=openid%20email&"))
  }

  // MARK: - Redirect URIs (the registration rule's own vectors)

  func testRedirectURIRule() {
    let nativeOK = [
      "com.example.aidd:/oauth/callback",
      "com.example.aidd://oauth/callback",
      "tw.com.aidd.app:/cb",
      "com.example-app.ios:/cb?x=1",
      "com.123app.x:/cb",
      "com.example.app:/cb%20x",
    ]
    let nativeBad = [
      "aidd:/cb",
      "myapp://callback",
      "javascript:alert(1)",
      "javascript:/x",
      "data:text/html,x",
      "file:///etc/passwd",
      "ftp://127.0.0.1/cb",
      "app.example.com:443/cb",
      "Com.Example.App:/cb",
      "com.example.app:/cb#frag",
      "com.example.app://user:pw@cb/x",
      "com.example.app://@cb/x",
      "com..example:/cb",
      "com.example-:/cb",
      "-com.example:/cb",
      "1com.example:/cb",
      "com.example+x.app:/cb",
      "com.example.app:/c b",
      "com.example.app:/cb\n",
      "com.example.app:/cb\t",
      "com.example.app:/é",
      "com.example.app:/*",
      "com.example.app:",
      "com.example.app:/",
      "com.example.app://",
      "com.example.app:cb",
      "com.example.app:/cb%2",
      "com.example.app:/a\\b",
      "com.example.app:/\"x\"",
      "com.example.app:/<x>",
      "com.example.app:/" + String(repeating: "a", count: privateUseMaxLength),
    ]
    for uri in nativeOK {
      XCTAssertTrue(isPrivateUseRedirectURI(uri), uri)
      XCTAssertNil(redirectURIProblem(uri), uri)
    }
    for uri in nativeBad {
      XCTAssertFalse(isPrivateUseRedirectURI(uri), uri)
      XCTAssertNotNil(redirectURIProblem(uri), uri)
    }
    for uri in ["https://app.example.com/cb", "http://127.0.0.1:4567/callback", "http://localhost:3000/auth/aipay/callback"] {
      XCTAssertNil(redirectURIProblem(uri), uri)
    }
    for uri in ["http://evil.example.com/cb", "http://[::1]:3000/cb", "ftp://127.0.0.1/x", "not a url", ""] {
      XCTAssertNotNil(redirectURIProblem(uri), uri)
    }
    XCTAssertTrue(isReverseDomainScheme("com.example"))
    XCTAssertFalse(isReverseDomainScheme("com"))
    XCTAssertFalse(isReverseDomainScheme("com."))
    XCTAssertFalse(isReverseDomainScheme(".com"))
    XCTAssertFalse(isReverseDomainScheme("com.exa_mple"))
  }

  func testUnregistrableRedirectURIIsRefusedBeforeTheBrowserOpens() {
    var config = testConfig
    config.redirectURI = "myapp://callback"
    XCTAssertThrowsError(try AIPayConnect.createConnectURL(config)) { error in
      let connectError = error as? ConnectError
      XCTAssertEqual(connectError?.kind, .configuration)
      XCTAssertTrue(connectError?.message.contains("reverse-domain") ?? false)
    }
  }

  func testCallbackMatching() {
    let custom = "com.example.aidd:/oauth/callback"
    XCTAssertTrue(callbackMatches(URL(string: "com.example.aidd:/oauth/callback?code=c&state=s")!, redirectURI: custom))
    XCTAssertTrue(callbackMatches(URL(string: "COM.EXAMPLE.AIDD:/oauth/callback?code=c")!, redirectURI: custom))
    XCTAssertFalse(callbackMatches(URL(string: "com.example.aidd:/other?code=c")!, redirectURI: custom))
    XCTAssertFalse(callbackMatches(URL(string: "com.evil.aidd:/oauth/callback?code=c")!, redirectURI: custom))
    let link = "https://app.example.com/auth/aipay"
    XCTAssertTrue(callbackMatches(URL(string: "https://app.example.com/auth/aipay?code=c")!, redirectURI: link))
    XCTAssertTrue(callbackMatches(URL(string: "https://app.example.com:443/auth/aipay?code=c")!, redirectURI: link))
    XCTAssertFalse(callbackMatches(URL(string: "https://evil.example.com/auth/aipay?code=c")!, redirectURI: link))
    XCTAssertFalse(callbackMatches(URL(string: "http://app.example.com/auth/aipay?code=c")!, redirectURI: link))
  }

  // MARK: - Callback and code exchange

  func testHandleCallbackExchangesTheCode() async throws {
    let transport = MockTransport([{ jsonResponse(200, tokenJSON(access: "at-1", refresh: "rt-1", id: "id-1")) }])
    let saved = try AIPayConnect.createConnectURL(testConfig)
    let callback = URL(string: "com.example.aidd:/oauth/callback?code=the-code&state=\(saved.state)&scope=openid")!
    let before = Date()
    let tokens = try await AIPayConnect.handleCallback(testConfig, callbackURL: callback, saved: saved, transport: transport)
    XCTAssertEqual(tokens.accessToken, "at-1")
    XCTAssertEqual(tokens.refreshToken, "rt-1")
    XCTAssertEqual(tokens.idToken, "id-1")
    XCTAssertEqual(tokens.expiresInSeconds, 900)
    XCTAssertEqual(tokens.tokenType, "bearer")
    XCTAssertEqual(tokens.grantedScopes, ["openid", "email", "ai.chat.create", "wallet.charge", "offline_access"])
    let expiresAt = try XCTUnwrap(tokens.expiresAt)
    XCTAssertGreaterThanOrEqual(expiresAt.timeIntervalSince(before), 899)

    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.method, "POST")
    XCTAssertEqual(request.url.absoluteString, "https://auth.aipay.test/oauth2/token")
    XCTAssertEqual(request.header("Content-Type"), "application/x-www-form-urlencoded")
    XCTAssertNil(request.header("Authorization"), "a public client sends no secret")
    XCTAssertEqual(
      request.form,
      [
        "grant_type": "authorization_code", "client_id": "client-123",
        "redirect_uri": "com.example.aidd:/oauth/callback", "code": "the-code", "code_verifier": saved.codeVerifier,
      ])
  }

  func testCallbackChecksComeBeforeAnyNetworkCall() async throws {
    let transport = MockTransport([{ jsonResponse(200, tokenJSON(access: "at")) }])
    let saved = try AIPayConnect.createConnectURL(testConfig)
    let base = "com.example.aidd:/oauth/callback"
    let cases: [(String, ConnectURL?, ConnectError.Kind)] = [
      ("\(base)?error=access_denied&error_description=The%20user%20declined&state=\(saved.state)", saved, .authorizationFailed),
      ("\(base)?code=c&state=\(saved.state)", nil, .missingFlowState),
      ("\(base)?code=c&state=other", saved, .stateMismatch),
      ("\(base)?code=c", saved, .stateMismatch),
      ("\(base)?state=\(saved.state)", saved, .missingCode),
      ("com.example.other:/oauth/callback?code=c&state=\(saved.state)", saved, .redirectMismatch),
    ]
    for (url, saved, kind) in cases {
      let error = await thrownError {
        try await AIPayConnect.handleCallback(testConfig, callbackURL: URL(string: url)!, saved: saved, transport: transport)
      }
      XCTAssertEqual((error as? ConnectError)?.kind, kind, url)
      XCTAssertEqual((error as? ConnectError)?.status, 400, url)
    }
    let denied = await thrownError {
      try await AIPayConnect.handleCallback(
        testConfig, callbackURL: URL(string: cases[0].0)!, saved: saved, transport: transport)
    }
    XCTAssertEqual((denied as? ConnectError)?.oauthError, "access_denied")
    XCTAssertEqual((denied as? ConnectError)?.body, "The user declined")
    XCTAssertTrue(transport.requests.isEmpty)
  }

  func testTokenEndpointErrors() async throws {
    let rejected = MockTransport([
      { jsonResponse(400, #"{"error":"invalid_grant","error_description":"The provided authorization grant is invalid"}"#) }
    ])
    let error = await thrownError {
      try await AIPayConnect.exchangeCode(testConfig, code: "c", codeVerifier: "v", transport: rejected)
    }
    let connectError = try XCTUnwrap(error as? ConnectError)
    XCTAssertEqual(connectError.kind, .tokenEndpoint)
    XCTAssertEqual(connectError.status, 400)
    XCTAssertEqual(connectError.oauthError, "invalid_grant")
    XCTAssertTrue(connectError.body.contains("authorization grant is invalid"))

    let empty = MockTransport([{ jsonResponse(200, #"{"token_type":"bearer"}"#) }])
    let emptyError = await thrownError {
      try await AIPayConnect.exchangeCode(testConfig, code: "c", codeVerifier: "v", transport: empty)
    }
    XCTAssertEqual((emptyError as? ConnectError)?.kind, .invalidResponse)

    let offline = MockTransport { _, _ in throw URLError(.notConnectedToInternet) }
    let offlineError = await thrownError {
      try await AIPayConnect.refreshAccessToken(testConfig, refreshToken: "rt", transport: offline)
    }
    XCTAssertEqual((offlineError as? AIPayTransportError)?.phase, .connection)
  }

  func testRefreshForm() async throws {
    let transport = MockTransport([{ jsonResponse(200, tokenJSON(access: "at-2", refresh: "rt-2")) }])
    let tokens = try await AIPayConnect.refreshAccessToken(testConfig, refreshToken: "rt-1", transport: transport)
    XCTAssertEqual(tokens.refreshToken, "rt-2")
    XCTAssertEqual(
      transport.requests.first?.form,
      ["grant_type": "refresh_token", "client_id": "client-123", "refresh_token": "rt-1"])
  }

  func testUserInfo() async throws {
    let transport = MockTransport([
      { jsonResponse(200, #"{"sub":"pairwise-1","email":"a@example.com","email_verified":true}"#) }
    ])
    let info = try await AIPayConnect.getUserInfo(testConfig, accessToken: "at-1", transport: transport)
    XCTAssertEqual(info, AIPayUserInfo(sub: "pairwise-1", email: "a@example.com", emailVerified: true, name: nil))
    XCTAssertEqual(transport.requests.first?.url.absoluteString, "https://auth.aipay.test/userinfo")
    XCTAssertEqual(transport.requests.first?.header("Authorization"), "Bearer at-1")

    let expired = MockTransport([{ jsonResponse(401, #"{"error":"request_unauthorized"}"#) }])
    let error = await thrownError { try await AIPayConnect.getUserInfo(testConfig, accessToken: "x", transport: expired) }
    XCTAssertEqual((error as? ConnectError)?.kind, .userInfoEndpoint)
    XCTAssertEqual((error as? ConnectError)?.status, 401)

    let noSub = MockTransport([{ jsonResponse(200, #"{"email":"a@example.com"}"#) }])
    let noSubError = await thrownError { try await AIPayConnect.getUserInfo(testConfig, accessToken: "x", transport: noSub) }
    XCTAssertEqual((noSubError as? ConnectError)?.kind, .invalidResponse)
  }

  func testRevokeForm() async throws {
    let transport = MockTransport([{ jsonResponse(200, "") }])
    try await AIPayConnect.revokeToken(testConfig, token: "rt-1", transport: transport)
    XCTAssertEqual(transport.requests.first?.url.absoluteString, "https://auth.aipay.test/oauth2/revoke")
    XCTAssertEqual(transport.requests.first?.form, ["token": "rt-1", "client_id": "client-123"])
  }

  func testCallbackQueryIsFormDecoded() throws {
    // RFC 6749 4.1.2 sends the response form-encoded: + is a space, %2B a plus; the first value wins.
    let url = try XCTUnwrap(URL(string: "com.example.aidd:/cb?code=a%2Bb+c&code=second&state=%E5%8F%B0&error_description=The+user+declined&empty#code=fragment"))
    let items = queryItems(of: url)
    XCTAssertEqual(items["code"], "a+b c")
    XCTAssertEqual(items["state"], "台")
    XCTAssertEqual(items["error_description"], "The user declined")
    XCTAssertEqual(items["empty"], "")
    XCTAssertTrue(queryItems(of: try XCTUnwrap(URL(string: "com.example.aidd:/cb"))).isEmpty)
    // A malformed escape or invalid UTF-8 is refused (and that item dropped).
    XCTAssertNil(formDecode("%zz"))
    XCTAssertNil(formDecode("%e5"))
    XCTAssertNil(formDecode("abc%2"))
    XCTAssertEqual(formDecode("%E5%8F%B0+%41"), "台 A")
  }

  func testFormEncodingIsStrict() {
    XCTAssertEqual(percentEncode("a b+c&d=e/f:g~h.i_j-k"), "a%20b%2Bc%26d%3De%2Ff%3Ag~h.i_j-k")
    XCTAssertEqual(percentEncode("台"), "%E5%8F%B0")
    XCTAssertEqual(formEncode([("x", "1 2"), ("y", "")]), "x=1%202&y=")
  }

  // MARK: - Secrets stay out of descriptions

  func testTokensNeverAppearInDescriptions() throws {
    let tokens = TokenSet(
      accessToken: "secret-access", refreshToken: "secret-refresh", idToken: "secret-id", expiresInSeconds: 900,
      scope: "openid", tokenType: "bearer", expiresAt: nil)
    var dumped = ""
    dump(tokens, to: &dumped)
    for text in [tokens.description, tokens.debugDescription, "\(tokens)", String(reflecting: tokens), dumped] {
      XCTAssertFalse(text.contains("secret"), text)
    }
    let request = try AIPayConnect.createConnectURL(testConfig)
    var dumpedRequest = ""
    dump(request, to: &dumpedRequest)
    for text in [request.description, String(reflecting: request), dumpedRequest] {
      XCTAssertFalse(text.contains(request.codeVerifier), text)
      XCTAssertFalse(text.contains("state: \(request.state)"), text)
    }
    let keys = RequestKeys(idempotencyKey: "idem-1", replayKey: "replay-secret-key")
    XCTAssertFalse("\(keys)".contains("replay-secret-key"))
    XCTAssertFalse(String(reflecting: keys).contains("replay-secret-key"))
    var dumpedKeys = ""
    dump(keys, to: &dumpedKeys)
    XCTAssertFalse(dumpedKeys.contains("replay-secret-key"), dumpedKeys)
    XCTAssertTrue(dumpedKeys.contains("idem-1"), dumpedKeys)
  }

  func testConstantTimeEquals() {
    XCTAssertTrue(constantTimeEquals("abc", "abc"))
    XCTAssertFalse(constantTimeEquals("abc", "abd"))
    XCTAssertFalse(constantTimeEquals("abc", "ab"))
    XCTAssertTrue(constantTimeEquals("", ""))
  }
}
