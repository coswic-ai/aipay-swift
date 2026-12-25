import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Where and how your app signs users in with AI Pay (OAuth 2.0 authorization code + PKCE S256 +
/// OpenID Connect). A native app is a public client: there is no client secret.
public struct ConnectConfig: Sendable, Equatable {
  /// The AI Pay authorization server origin, for example `https://auth.aipay.example` (the developer
  /// guide of the environment you integrate with lists it). https is required, except for a loopback
  /// address during local development.
  public var authOrigin: URL
  /// Your app's client_id (the Console shows it).
  public var clientId: String
  /// A redirect URI registered for your app, matched character for character:
  /// - an https Universal Link / App Link on your domain (preferred), for example
  ///   `https://yourapp.com/auth/aipay`;
  /// - a reverse-domain custom scheme, for example `com.yourapp.ios:/oauth/callback` (lowercase, at
  ///   least two labels, the part after the colon starting with `/`). The user confirms every
  ///   authorization that returns to a custom scheme.
  public var redirectURI: String
  /// The scopes to request. The default signs the user in, lets your app spend from their AI balance on
  /// chat, and includes `offline_access` so `AIPaySession` can keep them signed in.
  public var scopes: [String]

  /// `openid email ai.chat.create wallet.charge offline_access`.
  ///
  /// `offline_access` gives a refresh token (30 days, rotating), which `AIPaySession` keeps in this
  /// device's Keychain and uses to renew the 15-minute access token. Leave it out to have the user
  /// authorize again whenever the access token expires. A sign-in-only app asks for `openid email`.
  public static let defaultScopes = ["openid", "email", "ai.chat.create", "wallet.charge", "offline_access"]

  public init(authOrigin: URL, clientId: String, redirectURI: String, scopes: [String] = ConnectConfig.defaultScopes) {
    self.authOrigin = authOrigin
    self.clientId = clientId
    self.redirectURI = redirectURI
    self.scopes = scopes
  }
}

/// A sign-in in progress: the authorization URL to show, and the secrets your app keeps until the
/// callback arrives (`state` against CSRF, `codeVerifier` for PKCE). Never log it.
public struct ConnectURL: Sendable, Equatable, Codable {
  /// The authorization endpoint (`/oauth2/auth`) with every parameter set.
  public let url: URL
  public let state: String
  public let codeVerifier: String
}

extension ConnectURL: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  // The URL carries the state: print only where it goes.
  public var description: String {
    "ConnectURL(url: <authorization URL at \(url.host ?? "?")>, state: <redacted>, codeVerifier: <redacted>)"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["host": url.host as Any], displayStyle: .struct) }
}

/// Tokens from the token endpoint.
public struct TokenSet: Sendable, Equatable, Codable {
  /// The access token for the API (15 minutes).
  public var accessToken: String
  /// Present only when `offline_access` was granted. Rotating: every renewal returns a new one and the
  /// old one stops working at once.
  public var refreshToken: String?
  /// The OpenID Connect id_token (a JWT), present when `openid` was granted. To learn who the user is,
  /// prefer `AIPayConnect.getUserInfo` (the server checks the token; no JWT library needed).
  public var idToken: String?
  public var expiresInSeconds: Int
  /// The scopes actually granted (space-separated); the user may grant fewer than requested.
  public var scope: String
  public var tokenType: String
  /// When the access token expires, counted from when the token request was sent; nil when the server
  /// did not say.
  public var expiresAt: Date?

  public init(
    accessToken: String, refreshToken: String?, idToken: String?, expiresInSeconds: Int, scope: String,
    tokenType: String, expiresAt: Date?
  ) {
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.idToken = idToken
    self.expiresInSeconds = expiresInSeconds
    self.scope = scope
    self.tokenType = tokenType
    self.expiresAt = expiresAt
  }

  /// The granted scopes as a list.
  public var grantedScopes: [String] { scope.split(separator: " ").map(String.init) }
}

extension TokenSet: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  // Tokens never reach logs, crash reports or the debugger's summaries.
  public var description: String {
    "TokenSet(accessToken: <redacted>, refreshToken: \(refreshToken == nil ? "nil" : "<redacted>"), idToken: \(idToken == nil ? "nil" : "<redacted>"), scope: \(scope), expiresAt: \(expiresAt.map { "\($0)" } ?? "nil"))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror {
    Mirror(self, children: ["scope": scope, "tokenType": tokenType, "expiresAt": expiresAt as Any], displayStyle: .struct)
  }
}

/// Who the user is, from the OpenID Connect userinfo endpoint.
public struct AIPayUserInfo: Sendable, Equatable {
  /// The user's stable identifier for your app: use it as the account key, never the email (emails
  /// change). Each app sees a different `sub` for the same person.
  public let sub: String
  /// Present only when the `email` scope was granted; accounts opened with a Coswic account have none.
  public let email: String?
  /// Whether an external identity provider (such as Google sign-in) ever verified the email.
  public let emailVerified: Bool
  /// Present only when the `profile` scope was granted; accounts opened with a Coswic account have none.
  public let name: String?
}

/// A sign-in step that failed. Branch on `kind`; `oauthError` is the server's OAuth error code when it
/// sent one (`access_denied` when the user declined, `invalid_grant` when a code or refresh token is no
/// longer valid).
public struct ConnectError: Error, LocalizedError, CustomStringConvertible, Sendable {
  public enum Kind: String, Sendable, Equatable {
    /// The user closed the sign-in window.
    case cancelled
    /// The callback carried an OAuth error (`oauthError`; `access_denied` = the user declined).
    case authorizationFailed
    /// No sign-in is in progress (it was lost or replaced): start again.
    case missingFlowState
    /// The callback's `state` is not the one this sign-in sent (possible CSRF): start again.
    case stateMismatch
    /// The callback has no `code`.
    case missingCode
    /// The callback is not the configured redirect URI.
    case redirectMismatch
    /// The token endpoint answered with an error (`status`, `body`, `oauthError`).
    case tokenEndpoint
    /// The userinfo endpoint answered with an error (401: the access token is no longer valid).
    case userInfoEndpoint
    /// The revocation endpoint answered with an error.
    case revocationEndpoint
    /// A response that is not what the protocol specifies.
    case invalidResponse
    /// No usable tokens: the user has not signed in, signed out, or the session ended (the refresh token
    /// was rejected). Sign in again.
    case signInRequired
    /// The configuration cannot work (`message` says what to change).
    case configuration
  }

  public let kind: Kind
  public let message: String
  /// The HTTP status of the failing response (400 for a bad callback, 0 when no response is involved).
  public let status: Int
  /// The start of the server's error body (it carries no secrets), or the callback's error_description.
  public let body: String
  public let oauthError: String?
  /// Set when this error ended a chat request (the token could not be renewed after a 401): that
  /// request's keys. For `.signInRequired` sign in again; for any other kind try again later. Then resend
  /// the same payload with them to learn its outcome.
  public internal(set) var requestKeys: RequestKeys?

  public init(_ kind: Kind, _ message: String, status: Int = 0, body: String = "", oauthError: String? = nil) {
    self.kind = kind
    self.message = message
    self.status = status
    self.body = body
    self.oauthError = oauthError
    self.requestKeys = nil
  }

  public var errorDescription: String? { message }
  public var description: String {
    "ConnectError(\(kind.rawValue), status: \(status)\(oauthError.map { ", oauthError: \($0)" } ?? ""), message: \(message))"
  }
}

/// The OAuth steps one by one. Most apps use `AIPaySession`, which runs them and keeps the tokens.
public enum AIPayConnect {
  /// The audience of the API's access tokens.
  static let audience = "aipay-api"

  /// Builds the authorization URL, with a fresh `state` and PKCE verifier from the system CSPRNG. Keep
  /// the returned value until the callback arrives. Makes no network call.
  public static func createConnectURL(_ config: ConnectConfig) throws -> ConnectURL {
    if let problem = redirectURIProblem(config.redirectURI) {
      throw ConnectError(.configuration, problem)
    }
    guard !config.clientId.isEmpty else {
      throw ConnectError(.configuration, "AI Pay: ConnectConfig.clientId is empty (the Console shows your app's client_id)")
    }
    let codeVerifier = AIPayCrypto.randomBase64URL(32)  // 43 characters (RFC 7636)
    let state = AIPayCrypto.randomBase64URL(16)
    let query = formEncode([
      ("client_id", config.clientId),
      ("response_type", "code"),
      ("scope", config.scopes.joined(separator: " ")),
      ("state", state),
      ("redirect_uri", config.redirectURI),
      ("code_challenge", AIPayCrypto.codeChallenge(for: codeVerifier)),
      ("code_challenge_method", "S256"),
      ("audience", audience),
    ])
    let url = try endpoint(config, "/oauth2/auth", query: query)
    return ConnectURL(url: url, state: state, codeVerifier: codeVerifier)
  }

  /// Checks the callback (error, then state, then code) and exchanges its code for tokens.
  ///
  /// - Parameters:
  ///   - callbackURL: the whole URL the redirect delivered, query included.
  ///   - saved: the value `createConnectURL` returned for this sign-in; nil when it was lost (you get a
  ///     `missingFlowState` error).
  public static func handleCallback(
    _ config: ConnectConfig, callbackURL: URL, saved: ConnectURL?,
    transport: (any AIPayHTTPTransport)? = nil
  ) async throws -> TokenSet {
    let code = try checkCallback(config, callbackURL: callbackURL, saved: saved)
    // checkCallback returns only when `saved` is present.
    return try await exchangeCode(config, code: code, codeVerifier: saved!.codeVerifier, transport: transport)
  }

  /// The callback checks, without the exchange: returns the authorization code.
  static func checkCallback(_ config: ConnectConfig, callbackURL: URL, saved: ConnectURL?) throws -> String {
    guard callbackMatches(callbackURL, redirectURI: config.redirectURI) else {
      throw ConnectError(
        .redirectMismatch, "callback URL is not the configured redirect URI (restart the flow)", status: 400)
    }
    let items = queryItems(of: callbackURL)
    if let error = items["error"], !error.isEmpty {
      throw ConnectError(
        .authorizationFailed, "authorization failed: \(error)", status: 400,
        body: String((items["error_description"] ?? "").prefix(500)), oauthError: error)
    }
    guard let saved, !saved.state.isEmpty, !saved.codeVerifier.isEmpty else {
      throw ConnectError(
        .missingFlowState, "missing saved flow state (session lost or expired; restart the flow)", status: 400)
    }
    guard let state = items["state"], constantTimeEquals(state, saved.state) else {
      throw ConnectError(.stateMismatch, "state mismatch (possible CSRF; restart the flow)", status: 400)
    }
    guard let code = items["code"], !code.isEmpty else {
      throw ConnectError(.missingCode, "callback URL missing code", status: 400)
    }
    return code
  }

  /// Exchanges an authorization code for tokens (the verifier is the one `createConnectURL` made).
  public static func exchangeCode(
    _ config: ConnectConfig, code: String, codeVerifier: String, transport: (any AIPayHTTPTransport)? = nil
  ) async throws -> TokenSet {
    try await tokenRequest(
      config,
      form: [
        ("grant_type", "authorization_code"),
        ("client_id", config.clientId),
        ("redirect_uri", config.redirectURI),
        ("code", code),
        ("code_verifier", codeVerifier),
      ], transport: transport, now: Date())
  }

  /// Trades the refresh token for a new set. Store the refresh token that comes back: the old one stops
  /// working at once (rotation).
  public static func refreshAccessToken(
    _ config: ConnectConfig, refreshToken: String, transport: (any AIPayHTTPTransport)? = nil
  ) async throws -> TokenSet {
    try await refreshAccessToken(config, refreshToken: refreshToken, transport: transport, now: Date())
  }

  static func refreshAccessToken(
    _ config: ConnectConfig, refreshToken: String, transport: (any AIPayHTTPTransport)?, now: Date
  ) async throws -> TokenSet {
    try await tokenRequest(
      config,
      form: [
        ("grant_type", "refresh_token"),
        ("client_id", config.clientId),
        ("refresh_token", refreshToken),
      ], transport: transport, now: now)
  }

  /// The user's identity from the userinfo endpoint (the server checks the access token). A 401 means
  /// the token is no longer valid: renew it or sign in again.
  public static func getUserInfo(
    _ config: ConnectConfig, accessToken: String, transport: (any AIPayHTTPTransport)? = nil
  ) async throws -> AIPayUserInfo {
    let request = AIPayHTTPRequest(
      method: "GET", url: try endpoint(config, "/userinfo"), headers: ["Authorization": "Bearer \(accessToken)"])
    let (status, data) = try await send(request, transport: transport)
    guard (200..<300).contains(status) else {
      throw ConnectError(
        .userInfoEndpoint, "userinfo endpoint returned \(status)", status: status, body: bodyPrefix(data),
        oauthError: JSONValue.parse(data)?["error"]?.stringValue)
    }
    guard let json = JSONValue.parse(data), let sub = json["sub"]?.stringValue, !sub.isEmpty else {
      throw ConnectError(.invalidResponse, "userinfo response missing sub", status: status)
    }
    return AIPayUserInfo(
      sub: sub, email: json["email"]?.stringValue, emailVerified: json["email_verified"] == .bool(true),
      name: json["name"]?.stringValue)
  }

  /// Revokes a token at the authorization server (RFC 7009). Revoking the refresh token also ends the
  /// access tokens issued from it.
  public static func revokeToken(
    _ config: ConnectConfig, token: String, transport: (any AIPayHTTPTransport)? = nil
  ) async throws {
    let request = AIPayHTTPRequest(
      method: "POST", url: try endpoint(config, "/oauth2/revoke"),
      headers: ["Content-Type": "application/x-www-form-urlencoded"],
      body: Data(formEncode([("token", token), ("client_id", config.clientId)]).utf8))
    let (status, data) = try await send(request, transport: transport)
    guard (200..<300).contains(status) else {
      throw ConnectError(
        .revocationEndpoint, "revocation endpoint returned \(status)", status: status, body: bodyPrefix(data),
        oauthError: JSONValue.parse(data)?["error"]?.stringValue)
    }
  }

  // MARK: - Internals

  private static func tokenRequest(
    _ config: ConnectConfig, form: [(String, String)], transport: (any AIPayHTTPTransport)?, now: Date
  ) async throws -> TokenSet {
    let request = AIPayHTTPRequest(
      method: "POST", url: try endpoint(config, "/oauth2/token"),
      headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
      body: Data(formEncode(form).utf8))
    let (status, data) = try await send(request, transport: transport)
    guard (200..<300).contains(status) else {
      // The body is the server's error description (no secrets), cut short.
      throw ConnectError(
        .tokenEndpoint, "token endpoint returned \(status)", status: status, body: bodyPrefix(data),
        oauthError: JSONValue.parse(data)?["error"]?.stringValue)
    }
    guard let json = JSONValue.parse(data), let accessToken = json["access_token"]?.stringValue,
      !accessToken.isEmpty
    else {
      throw ConnectError(.invalidResponse, "token response missing access_token", status: status)
    }
    let expiresIn = json["expires_in"]?.intValue ?? 0
    return TokenSet(
      accessToken: accessToken,
      refreshToken: json["refresh_token"]?.stringValue,
      idToken: json["id_token"]?.stringValue,
      expiresInSeconds: expiresIn,
      scope: json["scope"]?.stringValue ?? "",
      tokenType: json["token_type"]?.stringValue ?? "bearer",
      expiresAt: expiresIn > 0 ? now.addingTimeInterval(TimeInterval(expiresIn)) : nil)
  }

  /// Sends and reads the whole (bounded) response; transport failures become `AIPayTransportError`.
  private static func send(_ request: AIPayHTTPRequest, transport: (any AIPayHTTPTransport)?) async throws -> (Int, Data) {
    let transport = transport ?? URLSessionTransport.shared
    let response: AIPayHTTPResponse
    do {
      response = try await transport.send(request)
    } catch {
      throw AIPayTransportError(phase: .connection, underlying: error, requestKeys: nil)
    }
    do {
      return (response.status, try await response.collectBody(limit: 1024 * 1024))
    } catch {
      throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: nil)
    }
  }

  private static func bodyPrefix(_ data: Data) -> String {
    String(String(decoding: data.prefix(2048), as: UTF8.self).prefix(500))
  }

  /// `authOrigin` with `path` (any path in the origin is replaced, as `new URL(path, origin)` does).
  static func endpoint(_ config: ConnectConfig, _ path: String, query: String? = nil) throws -> URL {
    guard var components = URLComponents(url: config.authOrigin, resolvingAgainstBaseURL: false),
      let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty
    else {
      throw ConnectError(
        .configuration,
        "AI Pay: ConnectConfig.authOrigin must be an absolute URL such as https://auth.aipay.example (got \(config.authOrigin.absoluteString))")
    }
    guard scheme == "https" || (scheme == "http" && isLoopbackHost(host)) else {
      throw ConnectError(
        .configuration,
        "AI Pay: ConnectConfig.authOrigin must use https (http only for 127.0.0.1 or localhost; got \(config.authOrigin.absoluteString))")
    }
    components.path = path
    components.percentEncodedQuery = query
    components.fragment = nil
    components.user = nil
    components.password = nil
    guard let url = components.url else {
      throw ConnectError(.configuration, "AI Pay: cannot build \(path) from ConnectConfig.authOrigin")
    }
    return url
  }
}

// MARK: - Redirect URIs

/// Why `uri` cannot be a redirect URI an AI Pay app registers, or nil when it can. The same rule as app
/// registration: https anywhere; http only on 127.0.0.1 or localhost; or an RFC 8252 §7.1 reverse-domain
/// custom scheme.
func redirectURIProblem(_ uri: String) -> String? {
  if let components = URLComponents(string: uri), let scheme = components.scheme?.lowercased() {
    if scheme == "https" {
      if let host = components.host, !host.isEmpty { return nil }
    } else if scheme == "http" {
      if let host = components.host, isLoopbackName(host) { return nil }
      return "AI Pay: an http redirect URI is accepted only on 127.0.0.1 or localhost; use https (a Universal Link / App Link) or a reverse-domain custom scheme such as com.yourapp.ios:/oauth/callback (got \(uri))"
    }
  }
  if isPrivateUseRedirectURI(uri) { return nil }
  return "AI Pay: the redirect URI must be an https URL (a Universal Link / App Link) or a reverse-domain custom scheme such as com.yourapp.ios:/oauth/callback: all lowercase, at least two dot-separated parts, then a colon and a path starting with /; a dotless scheme such as myapp:// is not accepted (got \(uri))"
}

let privateUseMaxLength = 2048

/// `com.example.app` and the like: a lowercase reverse domain name with at least two labels.
func isReverseDomainScheme(_ scheme: Substring) -> Bool {
  let labels = scheme.split(separator: ".", omittingEmptySubsequences: false)
  guard labels.count >= 2 else { return false }
  for (index, label) in labels.enumerated() {
    let bytes = Array(label.utf8)
    guard let first = bytes.first, let last = bytes.last else { return false }
    let isLower = { (b: UInt8) in b >= 0x61 && b <= 0x7A }
    let isDigit = { (b: UInt8) in b >= 0x30 && b <= 0x39 }
    if index == 0 ? !isLower(first) : !(isLower(first) || isDigit(first)) { return false }
    if !(isLower(last) || isDigit(last)) { return false }
    if !bytes.allSatisfy({ isLower($0) || isDigit($0) || $0 == 0x2D }) { return false }
  }
  return true
}

/// RFC 8252 §7.1 private-use scheme redirect in AI Pay's strict form: reverse-domain scheme, then a part
/// that starts with `/`, is not only slashes, and uses only letters, digits, `-._~!$&+,;=:/?` and `%XX`
/// (so no credentials, no fragment, no spaces).
func isPrivateUseRedirectURI(_ uri: String) -> Bool {
  guard uri.count <= privateUseMaxLength, uri.utf16.count <= privateUseMaxLength,
    let colon = uri.firstIndex(of: ":"), colon > uri.startIndex
  else { return false }
  let scheme = uri[..<colon]
  let rest = Array(uri[uri.index(after: colon)...].utf8)
  guard isReverseDomainScheme(scheme), rest.first == 0x2F, rest.contains(where: { $0 != 0x2F }) else { return false }
  let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~!$&+,;=:/?".utf8)
  var index = 0
  while index < rest.count {
    let byte = rest[index]
    if byte == 0x25 {
      guard index + 2 < rest.count, isHexDigit(rest[index + 1]), isHexDigit(rest[index + 2]) else { return false }
      index += 3
    } else if allowed.contains(byte) {
      index += 1
    } else {
      return false
    }
  }
  return true
}

private func isHexDigit(_ byte: UInt8) -> Bool {
  (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x46) || (byte >= 0x61 && byte <= 0x66)
}

/// 127.0.0.1 or localhost (the names app registration accepts for http).
func isLoopbackName(_ host: String) -> Bool {
  let host = host.lowercased()
  return host == "127.0.0.1" || host == "localhost"
}

/// Loopback for the authorization server origin during local development (also `::1`).
func isLoopbackHost(_ host: String) -> Bool {
  isLoopbackName(host) || host == "::1" || host == "[::1]"
}

/// Whether `callback` is a redirect to `redirectURI`: the same scheme, host, port and path. The query of
/// the callback carries the result.
func callbackMatches(_ callback: URL, redirectURI: String) -> Bool {
  guard let expected = URLComponents(string: redirectURI),
    let actual = URLComponents(url: callback, resolvingAgainstBaseURL: false)
  else { return false }
  return expected.scheme?.lowercased() == actual.scheme?.lowercased()
    && (expected.host ?? "").lowercased() == (actual.host ?? "").lowercased()
    && effectivePort(expected) == effectivePort(actual)
    && normalizedPath(expected) == normalizedPath(actual)
}

private func effectivePort(_ components: URLComponents) -> Int? {
  if let port = components.port { return port }
  switch components.scheme?.lowercased() {
  case "https": return 443
  case "http": return 80
  default: return nil
  }
}

private func normalizedPath(_ components: URLComponents) -> String {
  let path = components.percentEncodedPath
  // An https URL with no path is the same as "/".
  if path.isEmpty, components.host != nil { return "/" }
  return path
}

/// The callback's query parameters (the first value of each name), decoded as
/// `application/x-www-form-urlencoded` as RFC 6749 4.1.2 sends them: `+` is a space (the authorization server
/// writes `error_description` that way). A name or value with a malformed escape is dropped.
func queryItems(of url: URL) -> [String: String] {
  var items: [String: String] = [:]
  guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery else { return items }
  for pair in query.split(separator: "&") {
    let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
    guard let name = formDecode(String(parts[0])), items[name] == nil,
      let value = formDecode(parts.count > 1 ? String(parts[1]) : "")
    else { continue }
    items[name] = value
  }
  return items
}

/// One `application/x-www-form-urlencoded` name or value: `+` is a space, `%XX` a byte, the bytes UTF-8. Nil for
/// a malformed escape or invalid UTF-8 (the same everywhere, unlike `removingPercentEncoding`).
func formDecode(_ text: String) -> String? {
  let input = Array(text.utf8)
  var output: [UInt8] = []
  output.reserveCapacity(input.count)
  var index = 0
  while index < input.count {
    switch input[index] {
    case UInt8(ascii: "+"):
      output.append(UInt8(ascii: " "))
      index += 1
    case UInt8(ascii: "%"):
      guard index + 2 < input.count, let high = hexValue(input[index + 1]), let low = hexValue(input[index + 2])
      else { return nil }
      output.append(high << 4 | low)
      index += 3
    default:
      output.append(input[index])
      index += 1
    }
  }
  return String(bytes: output, encoding: .utf8)
}

private func hexValue(_ byte: UInt8) -> UInt8? {
  switch byte {
  case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
  case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
  case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
  default: return nil
  }
}

/// `application/x-www-form-urlencoded`, strict: everything but ALPHA, DIGIT and `-._~` is percent-encoded.
func formEncode(_ pairs: [(String, String)]) -> String {
  pairs.map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }.joined(separator: "&")
}

func percentEncode(_ text: String) -> String {
  var result = ""
  result.reserveCapacity(text.utf8.count)
  for byte in text.utf8 {
    switch byte {
    case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x7E:
      result.unicodeScalars.append(Unicode.Scalar(byte))
    default:
      result += String(format: "%%%02X", byte)
    }
  }
  return result
}

/// Compares two secrets without stopping at the first difference.
func constantTimeEquals(_ a: String, _ b: String) -> Bool {
  let x = Array(a.utf8)
  let y = Array(b.utf8)
  guard x.count == y.count else { return false }
  var difference: UInt8 = 0
  for index in 0..<x.count { difference |= x[index] ^ y[index] }
  return difference == 0
}
