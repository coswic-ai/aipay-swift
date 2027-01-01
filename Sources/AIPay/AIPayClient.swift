import Foundation

/// Supplies the user's access token to `AIPayClient`. `AIPaySession` is the usual one: it keeps the
/// tokens in the Keychain and renews them.
public protocol AIPayAccessTokenProvider: Sendable {
  /// A token that is valid now (renewed first when it is about to expire).
  func accessToken() async throws -> String
  /// The API answered 401 to `rejectedAccessToken`: return a newer token to resend the same request
  /// with, or nil when there is none (the 401 is then thrown).
  func refreshAfterUnauthorized(rejectedAccessToken: String) async throws -> String?
}

/// A fixed access token: no renewal (a 401 is thrown as it is).
struct StaticAccessToken: AIPayAccessTokenProvider, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  let token: String
  func accessToken() async throws -> String { token }
  func refreshAfterUnauthorized(rejectedAccessToken: String) async throws -> String? { nil }

  // A bearer credential: never print it (`dump(client)` and the debugger reach it through the client).
  var description: String { "StaticAccessToken(<redacted>)" }
  var debugDescription: String { description }
  var customMirror: Mirror { Mirror(self, children: ["token": "<redacted>"], displayStyle: .struct) }
}

/// Clock, sleep and jitter, replaceable in tests.
struct AIPayEnvironment: Sendable {
  var now: @Sendable () -> Date = { Date() }
  var sleep: @Sendable (_ nanoseconds: UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) }
  var jitterMilliseconds: @Sendable () -> Int = { Int.random(in: 0..<100) }
}

/// A client bound to one user's authorization.
///
/// - `chat.completions.create` / `stream`: an Idempotency-Key (UUID) is generated for every request, and
///   a Replay-Key when `autoReplayKey` is on. Every error a request ends with keeps that pair
///   (`requestKeysOf(error)`): resend the same payload with it to learn the outcome of a lost response.
/// - Automatic chat retries, with the same keys and exponential backoff that honors `Retry-After`: only
///   `ProviderError` with `retryable: true`, `RateLimitedError`, and a request that got no response. A
///   same-key POST is not read-only. Unknown-outcome errors, error frames inside a stream and failures
///   while reading a response body are never retried automatically.
/// - A chat 401 makes the token provider renew the token once and the same request is sent again (same
///   keys): nothing ran on a 401.
/// - Chat 422 `budget_exceeded`: by default `maxTokens` is shrunk to the server-priced output ceiling and the request
///   is sent once more with new keys (a 422 ran nothing and took no key; the payload changed).
///
/// Media calls send one POST. A 401 is returned to the caller without automatic renewal or retry.
/// Tokens and the Replay-Key travel only in headers; the SDK logs nothing.
public final class AIPayClient: Sendable {
  public struct Options: Sendable {
    /// Retries of retryable errors (default 2; the one 422 shrink and the one 401 renewal not counted).
    public var maxRetries: Int
    /// Generate a Replay-Key for every chat request (default false). With it, a lost response can be
    /// recovered verbatim within 15 minutes by resending the same keys; without it the Idempotency-Key
    /// still returns the receipt. Off by default because every Replay-Key costs the server a
    /// deliberately slow key derivation.
    public var autoReplayKey: Bool
    /// On 422, shrink `maxTokens` to the server-priced output ceiling and retry once with new keys (default true).
    public var shrinkOnBudgetExceeded: Bool

    public init(maxRetries: Int = 2, autoReplayKey: Bool = false, shrinkOnBudgetExceeded: Bool = true) {
      self.maxRetries = maxRetries
      self.autoReplayKey = autoReplayKey
      self.shrinkOnBudgetExceeded = shrinkOnBudgetExceeded
    }
  }

  public let chat: Chat
  public let models: Models
  let core: ClientCore

  /// A client for a session that keeps and renews the tokens (the usual case on iOS).
  public convenience init(
    baseURL: URL, session: AIPaySession, options: Options = Options(), transport: (any AIPayHTTPTransport)? = nil
  ) {
    self.init(baseURL: baseURL, tokenProvider: session, options: options, transport: transport)
  }

  /// A client for a fixed access token (15 minutes; no renewal).
  public convenience init(
    baseURL: URL, accessToken: String, options: Options = Options(), transport: (any AIPayHTTPTransport)? = nil
  ) {
    self.init(baseURL: baseURL, tokenProvider: StaticAccessToken(token: accessToken), options: options, transport: transport)
  }

  public convenience init(
    baseURL: URL, tokenProvider: any AIPayAccessTokenProvider, options: Options = Options(),
    transport: (any AIPayHTTPTransport)? = nil
  ) {
    self.init(
      baseURL: baseURL, tokenProvider: tokenProvider, options: options,
      transport: transport ?? URLSessionTransport.shared, environment: AIPayEnvironment())
  }

  init(
    baseURL: URL, tokenProvider: any AIPayAccessTokenProvider, options: Options,
    transport: any AIPayHTTPTransport, environment: AIPayEnvironment
  ) {
    let core = ClientCore(
      baseURL: baseURL, tokenProvider: tokenProvider, options: options, transport: transport,
      environment: environment)
    self.core = core
    self.chat = Chat(completions: ChatCompletions(core: core))
    self.models = Models(core: core)
  }

  public struct Chat: Sendable {
    public let completions: ChatCompletions
  }

  /// `POST /v1/chat/completions`.
  public struct ChatCompletions: Sendable {
    let core: ClientCore

    /// A non-streaming chat request. The response carries the receipt (`aipay`).
    public func create(_ params: ChatParams) async throws -> ChatCompletion {
      switch try await core.sendChat(params, stream: false) {
      case .completion(let completion, _): return completion
      case .events(_, let keys):
        throw AIPayTransportError(
          phase: .response, underlying: UnexpectedEventStream(), requestKeys: keys)
      }
    }

    /// A streaming chat request. Errors before the stream opens (401, 402, 422, 429, 503 …) are thrown
    /// here; errors after it opens are thrown while iterating, and a stream that ends without its receipt
    /// throws `StreamTruncatedError`. Iterate it once.
    public func stream(_ params: ChatParams) async throws -> ChatStream {
      switch try await core.sendChat(params, stream: true) {
      case .completion(let completion, let keys): return ChatStream(replay: completion, requestKeys: keys)
      case .events(let body, let keys):
        return ChatStream(body: body, requestKeys: keys, candidates: params.candidates,
          fixedAudio: params.modalities?.contains("audio") == true && params.audio == nil)
      }
    }
  }

  /// `GET /v1/models` (public: sent without the user's token).
  public struct Models: Sendable {
    let core: ClientCore

    /// The catalog, cached for at most 30 seconds and never past the earliest `valid_until`. Prices here
    /// are only for estimates; the authoritative amount is always the receipt.
    public func list() async throws -> [ModelInfo] {
      try await core.listModels()
    }
  }
}

struct UnexpectedEventStream: Error, CustomStringConvertible {
  var description: String { "a non-streaming request received an event stream" }
}

struct InvalidJSONBody: Error, CustomStringConvertible {
  var description: String { "the response body is not JSON" }
}

private let backoffBaseMilliseconds = 250
private let rateLimitBackoffMilliseconds = 1000
private let modelsCacheSeconds: TimeInterval = 30

final class ClientCore: Sendable {
  enum ChatOutcome {
    case completion(ChatCompletion, RequestKeys)
    case events(AsyncThrowingStream<Data, any Error>, RequestKeys)
  }

  let baseURL: String
  let tokenProvider: any AIPayAccessTokenProvider
  let options: AIPayClient.Options
  let transport: any AIPayHTTPTransport
  let environment: AIPayEnvironment
  let modelsCache = ModelsCache()

  init(
    baseURL: URL, tokenProvider: any AIPayAccessTokenProvider, options: AIPayClient.Options,
    transport: any AIPayHTTPTransport, environment: AIPayEnvironment
  ) {
    var base = baseURL.absoluteString
    if base.hasSuffix("/") { base.removeLast() }
    self.baseURL = base
    self.tokenProvider = tokenProvider
    self.options = options
    self.transport = transport
    self.environment = environment
  }

  /// The access token travels to the base URL: https only (http only on 127.0.0.1 or localhost).
  func checkBaseURL() throws {
    guard let components = URLComponents(string: baseURL), let scheme = components.scheme?.lowercased(),
      let host = components.host, !host.isEmpty,
      scheme == "https" || (scheme == "http" && isLoopbackHost(host))
    else {
      throw ConnectError(
        .configuration,
        "AI Pay: the API base URL must use https (http only for 127.0.0.1 or localhost; got \(baseURL))")
    }
  }

  func url(_ path: String) -> URL {
    // The base came from a URL and the path is a fixed ASCII string, so this always parses.
    URL(string: baseURL + path)!
  }

  func sendChat(_ params: ChatParams, stream: Bool) async throws -> ChatOutcome {
    try checkBaseURL()
    let maxRetries = max(0, options.maxRetries)
    var idempotencyKey = params.idempotencyKey ?? AIPayCrypto.randomUUID()
    var replayKey = params.replayKey ?? (options.autoReplayKey ? generateReplayKey() : nil)
    var requestParams = params
    var shrunk = false
    var renewed = false
    var retriesLeft = maxRetries
    var token = try await tokenProvider.accessToken()

    while true {
      let keys = RequestKeys(
        idempotencyKey: idempotencyKey, replayKey: replayKey,
        sentOutputLimits: SentOutputLimits(maxTokens: requestParams.maxTokens,
                                           maxCompletionTokens: requestParams.maxCompletionTokens))
      let body = try ChatRequestBody(params: requestParams, stream: stream).serialized()
      var headers = [
        "Authorization": "Bearer \(token)",
        "Content-Type": "application/json",
        "Idempotency-Key": idempotencyKey,
      ]
      if let replayKey { headers["Replay-Key"] = replayKey }
      let request = AIPayHTTPRequest(method: "POST", url: url("/v1/chat/completions"), headers: headers, body: body)

      let response: AIPayHTTPResponse
      do {
        response = try await transport.send(request)
      } catch {
        // No response: this does not prove the request did not run. A same-key resend keeps the
        // protection of a settled or in-flight request; cancellation is never retried.
        let failure = AIPayTransportError(phase: .connection, underlying: error, requestKeys: keys)
        if retriesLeft > 0, !isCancellationError(error), !Task.isCancelled {
          retriesLeft -= 1
          try await backoff(attempt: maxRetries - retriesLeft, base: backoffBaseMilliseconds, minimum: nil, otherwise: failure)
          continue
        }
        throw failure
      }

      if (200..<300).contains(response.status) {
        let contentType = response.header("content-type") ?? ""
        if stream, contentType.contains("text/event-stream") {
          return .events(response.body, keys)
        }
        // Headers can arrive after settlement while the body is lost: keep the exact keys for a
        // caller-decided recovery; never turn a read or decoding failure into another POST.
        let data: Data
        do {
          data = try await response.collectBody(limit: SSEDataFrameParser.chatImageBytes)
        } catch {
          throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
        }
        guard let json = JSONValue.parse(data) else {
          throw AIPayTransportError(
            phase: .response, status: response.status, underlying: InvalidJSONBody(), requestKeys: keys)
        }
        do {
          let reply = try ChatCompletion(json: json)
          if let candidates = params.candidates {
            guard candidates.contains(reply.model), (reply.aipay.model ?? reply.model) == reply.model
            else { throw InvalidJSONBody() }
          }
          return .completion(reply, keys)
        } catch {
          throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
        }
      }

      let errorBody = try? await response.collectBody()
      let error = errorFromEnvelope(status: response.status, body: errorBody.flatMap(JSONValue.parse), requestKeys: keys)
      let retryAfter = parseRetryAfterMilliseconds(response.header("retry-after"))

      if response.status == 401, !renewed {
        // Nothing runs on a 401: renew once and send the same request (same keys) again.
        renewed = true
        let fresh: String?
        do {
          fresh = try await tokenProvider.refreshAfterUnauthorized(rejectedAccessToken: token)
        } catch {
          // An earlier attempt of this request may have run: whatever ends it keeps its keys.
          throw attachingRequestKeys(error, keys)
        }
        guard let fresh else { throw error }
        if Task.isCancelled {
          throw AIPayTransportError(phase: .connection, underlying: CancellationError(), requestKeys: keys)
        }
        token = fresh
        continue
      }
      if let providerError = error as? ProviderError, providerError.retryable, retriesLeft > 0 {
        retriesLeft -= 1
        try await backoff(attempt: maxRetries - retriesLeft, base: backoffBaseMilliseconds, minimum: retryAfter, otherwise: error)
        continue
      }
      if error is RateLimitedError, retriesLeft > 0 {
        retriesLeft -= 1
        try await backoff(attempt: maxRetries - retriesLeft, base: rateLimitBackoffMilliseconds, minimum: retryAfter, otherwise: error)
        continue
      }
      if let budget = error as? BudgetExceededError, budget.reason != "full_input_reserve",
        params.continuationReceipt == nil, params.candidates == nil, options.shrinkOnBudgetExceeded, !shrunk,
        let affordable = await affordableOutput(budget, model: inferenceModel(params.model, tee: params.provider?.tee == true, chat: true))
      {
        var current = requestParams.maxTokens ?? requestParams.maxCompletionTokens
        if current == nil && budget.details["max_affordable_output_tokens"] == nil {
          current = await defaultMaxTokens(model: inferenceModel(params.model, tee: params.provider?.tee == true, chat: true))
        }
        if affordable >= 1, affordable > Int64(params.reasoning?.maxTokens ?? 0),
          current == nil || affordable < Int64(current!), !Task.isCancelled {
          if params.maxCompletionTokens == nil || params.maxTokens != nil {
            requestParams.maxTokens = Int(clamping: affordable)
          }
          if params.maxCompletionTokens != nil { requestParams.maxCompletionTokens = Int(clamping: affordable) }
          shrunk = true
          // 422 = never executed, nothing charged, key not taken; the payload changed, so it is a new
          // request with its own keys.
          idempotencyKey = AIPayCrypto.randomUUID()
          if replayKey != nil { replayKey = generateReplayKey() }
          continue
        }
      }
      throw error
    }
  }

  /// Waits `base × 2^(attempt−1)` ms plus up to 100 ms of jitter, and at least `minimum` (Retry-After).
  /// Cancelled while waiting: throws `otherwise`, the error that would have been retried, so its keys are
  /// not lost.
  private func backoff(attempt: Int, base: Int, minimum: Int?, otherwise: any Error) async throws {
    let exponent = min(max(attempt - 1, 0), 20)
    let delay = max(base * (1 << exponent) + environment.jitterMilliseconds(), minimum ?? 0)
    do {
      try await environment.sleep(UInt64(delay) * 1_000_000)
    } catch {
      throw otherwise
    }
    if Task.isCancelled { throw otherwise }
  }

  func listModels() async throws -> [ModelInfo] {
    try checkBaseURL()
    let now = environment.now()
    if let cached = await modelsCache.get(now: now) { return cached }
    let response: AIPayHTTPResponse
    do {
      response = try await transport.send(AIPayHTTPRequest(method: "GET", url: url("/v1/models")))
    } catch {
      throw AIPayTransportError(phase: .connection, underlying: error, requestKeys: nil)
    }
    guard (200..<300).contains(response.status) else {
      let body = try? await response.collectBody()
      throw errorFromEnvelope(status: response.status, body: body.flatMap(JSONValue.parse), requestKeys: nil)
    }
    let data: Data
    do {
      data = try await response.collectBody()
    } catch {
      throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: nil)
    }
    guard let json = JSONValue.parse(data) else {
      throw AIPayTransportError(phase: .response, status: response.status, underlying: InvalidJSONBody(), requestKeys: nil)
    }
    let models = (json["data"]?.arrayValue ?? []).compactMap(ModelInfo.init(json:))
    // Cache for min(30 seconds, the earliest valid_until): a price edition has an expiry.
    var expiresAt = now.addingTimeInterval(modelsCacheSeconds)
    for model in models {
      if let text = model.pricing.validUntil, let validUntil = parseISO8601(text), validUntil < expiresAt {
        expiresAt = validUntil
      }
    }
    await modelsCache.set(models, expiresAt: expiresAt)
    return models
  }

  private func affordableOutput(_ budget: BudgetExceededError, model: String) async -> Int64? {
    if budget.details["max_affordable_output_tokens"] != nil {
      return budget.maxAffordableOutputTokens.map { Int64($0) }
    }
    // Legacy gateways do not include a prompt-aware quote.
    guard let currency = budget.maxAffordableUUsd, currency > 0,
      let price = await outputPricePerMillion(model: model) else { return nil }
    return mulDiv(currency, 95 * 1_000_000, price, times: 100)
  }

  /// The retail price per million output tokens in µUSD, or nil (no automatic shrinking) when it is
  /// unknown or the pricing policy is one this SDK does not know.
  private func outputPricePerMillion(model: String) async -> Int64? {
    guard let models = try? await listModels(), let row = models.first(where: { $0.id == model }),
      row.raw["aipay"]?["input_price_tiers"] == nil,
      row.raw["aipay"]?["extra_output_tokens_reserved"] == nil,
      let text = row.pricing.pricesPerMillionUUsd["out_tok"], isDigits(text), let price = Int64(text), price > 0
    else { return nil }
    switch row.pricing.pricingPolicy {
    case nil, "reference_markup_v1", "legacy_retail_share_v1": return price
    default: return nil
    }
  }

  private func defaultMaxTokens(model: String) async -> Int? {
    guard let models = try? await listModels() else { return nil }
    return models.first(where: { $0.id == model })?.defaultMaxOutputTokens
  }
}

actor ModelsCache {
  private var models: [ModelInfo]?
  private var expiresAt = Date.distantPast

  func get(now: Date) -> [ModelInfo]? {
    guard let models, now < expiresAt else { return nil }
    return models
  }

  func set(_ models: [ModelInfo], expiresAt: Date) {
    self.models = models
    self.expiresAt = expiresAt
  }
}

/// floor(a × b ÷ (c × times)) for non-negative a, b and positive c × times; nil when it overflows.
func mulDiv(_ a: Int64, _ b: Int64, _ c: Int64, times: Int64 = 1) -> Int64? {
  guard a >= 0, b >= 0, c > 0, times > 0 else { return nil }
  let (divisor, overflow) = c.multipliedReportingOverflow(by: times)
  guard !overflow else { return nil }
  let (high, low) = UInt64(a).multipliedFullWidth(by: UInt64(b))
  let d = UInt64(divisor)
  guard high < d else { return nil }
  let (quotient, _) = d.dividingFullWidth((high, low))
  return quotient <= UInt64(Int64.max) ? Int64(quotient) : nil
}

/// `Retry-After` in seconds (a number) as milliseconds; nil when absent or not a number.
func parseRetryAfterMilliseconds(_ value: String?) -> Int? {
  guard let value, let seconds = Double(value.trimmingCharacters(in: .whitespaces)), seconds.isFinite, seconds >= 0
  else { return nil }
  return Int(min((seconds * 1000).rounded(), 3_600_000))
}

func parseISO8601(_ text: String) -> Date? {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  if let date = formatter.date(from: text) { return date }
  formatter.formatOptions = [.withInternetDateTime]
  return formatter.date(from: text)
}
