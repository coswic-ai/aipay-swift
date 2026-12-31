import Foundation
import XCTest

@testable import AIPay

/// A scripted HTTP transport: records every request and answers through `handler`.
final class MockTransport: AIPayHTTPTransport, @unchecked Sendable {
  typealias Handler = @Sendable (_ request: AIPayHTTPRequest, _ index: Int) async throws -> AIPayHTTPResponse

  private let lock = NSLock()
  private var recorded: [AIPayHTTPRequest] = []
  private let handler: Handler

  init(_ handler: @escaping Handler) {
    self.handler = handler
  }

  /// Answers the requests in order with `responses` (the last one repeats).
  convenience init(_ responses: [@Sendable () throws -> AIPayHTTPResponse]) {
    self.init { _, index in try responses[min(index, responses.count - 1)]() }
  }

  var requests: [AIPayHTTPRequest] {
    lock.lock()
    defer { lock.unlock() }
    return recorded
  }

  func requests(path: String) -> [AIPayHTTPRequest] { requests.filter { $0.url.path == path } }

  private func record(_ request: AIPayHTTPRequest) -> Int {
    lock.lock()
    defer { lock.unlock() }
    recorded.append(request)
    return recorded.count - 1
  }

  func send(_ request: AIPayHTTPRequest) async throws -> AIPayHTTPResponse {
    let index = record(request)
    return try await handler(request, index)
  }
}

func bodyStream(_ chunks: [Data], failure: (any Error)? = nil) -> AsyncThrowingStream<Data, any Error> {
  AsyncThrowingStream { continuation in
    for chunk in chunks { continuation.yield(chunk) }
    if let failure { continuation.finish(throwing: failure) } else { continuation.finish() }
  }
}

func jsonResponse(_ status: Int, _ json: String, headers: [String: String] = [:]) -> AIPayHTTPResponse {
  var all = ["Content-Type": "application/json"]
  for (name, value) in headers { all[name] = value }
  return AIPayHTTPResponse(status: status, headers: all, body: bodyStream([Data(json.utf8)]))
}

func errorResponse(
  _ status: Int, _ code: String, details: String = "{}", headers: [String: String] = [:]
) -> AIPayHTTPResponse {
  jsonResponse(
    status, #"{"error":{"code":"\#(code)","message":"\#(code) message","request_id":"req-e","details":\#(details)}}"#,
    headers: headers)
}

/// An SSE response whose body arrives as `chunks` (raw text), optionally failing at the end.
func sseResponse(_ chunks: [String], failure: (any Error)? = nil) -> AIPayHTTPResponse {
  AIPayHTTPResponse(
    status: 200, headers: ["Content-Type": "text/event-stream; charset=utf-8"],
    body: bodyStream(chunks.map { Data($0.utf8) }, failure: failure))
}

/// `data: <payload>\n\n` for each payload.
func sseBody(_ payloads: [String]) -> String {
  payloads.map { "data: \($0)\n\n" }.joined()
}

func chunkFrame(delta: String, logprobs: String = "null", finishReason: String = "null") -> String {
  #"{"id":"chatcmpl_s","object":"chat.completion.chunk","model":"fake/fake-mini","choices":[{"index":0,"delta":\#(delta),"logprobs":\#(logprobs),"finish_reason":\#(finishReason)}]}"#
}

let receiptJSON =
  #"{"usage_event_id":"ue_1","hold_id":"h_1","amount_max_uusd":"5000","cost_uusd":"1234","breakdown":{"provider_cost_uusd":"1000","platform_fee_uusd":"134","app_margin_uusd":"100"},"currency":"USD","clamped":false,"replayed":false,"request_id":"req-1","total_charged_uusd":"1234","settlement_state":"settled"}"#

func receiptFrame(finishReason: String = "\"stop\"") -> String {
  #"{"id":"chatcmpl_s","object":"chat.completion.chunk","model":"fake/fake-mini","choices":[{"index":0,"delta":{},"logprobs":null,"finish_reason":\#(finishReason)}],"usage":{"prompt_tokens":3,"completion_tokens":2,"total_tokens":5},"aipay":\#(receiptJSON)}"#
}

let completionJSON =
  #"{"id":"chatcmpl_1","object":"chat.completion","model":"fake/fake-mini","choices":[{"index":0,"message":{"role":"assistant","content":"hi"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":1,"total_tokens":4},"aipay":\#(receiptJSON)}"#

let modelsJSON = #"""
  {"object":"list","data":[
    {"id":"fake/fake-mini","object":"model","owned_by":"fake","expiration_date":"2027-01-14","aipay":{"stop_selling_at":"2027-01-13T00:00:00.000Z",
      "operation":"chat","availability":{"status":"available","checked_at":"2026-12-18T00:00:00Z"},
      "prices_per_million_uusd":{"in_tok":"150000","out_tok":"600000"},
      "pricing_policy":"reference_markup_v1","markup_bps":1200,
      "default_max_output_tokens":1024,"hard_max_output_tokens":4096,
      "currency":"USD","pricing_version":1,"effective_from":"2026-01-01T00:00:00Z",
      "input_modalities":["text","image"],"output_modalities":["text"],
      "capabilities":{"image_limits":{"original":{"patch_size_pixels":32,"maximum_patches":10000,"maximum_resized_side_pixels":6000,"overflow":"resize"},"maximum_images":100,"maximum_side_pixels":8000,"maximum_request_decoded_bytes":20971520,"maximum_decoded_bytes_per_image":5242880},"tool_choice_modes":["auto","function"],"messages_api":{"tool_choice_modes":["auto","tool"],"endpoint":"/v1/messages","stream":true,"text_documents":true,"citations":"if_returned"},"inputs":["text","image"],"outputs":["text"],"parameters":{"tools":true,"tool_choice":true,"parallel_tool_calls":false,"response_format_json_object":true,"response_format_json_schema":false,"logprobs":false,"top_logprobs":false}}}},
    {"id":"fake/embed","object":"model","aipay":{"operation":"embeddings","availability":{"status":"unavailable","reason":"upstream_down"},"prices_per_million_uusd":{"in_tok":"20000"}}}
  ]}
  """#

/// Records requested sleeps instead of sleeping.
final class SleepRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [UInt64] = []

  var milliseconds: [UInt64] {
    lock.lock()
    defer { lock.unlock() }
    return recorded.map { $0 / 1_000_000 }
  }

  func record(_ nanoseconds: UInt64) {
    lock.lock()
    recorded.append(nanoseconds)
    lock.unlock()
  }
}

/// A flag one task sets and another reads.
final class Flag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  var isSet: Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set() {
    lock.lock()
    value = true
    lock.unlock()
  }
}

/// A one-time signal tasks can wait for.
actor Latch {
  private var isOpen = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func open() {
    isOpen = true
    let all = waiting
    waiting = []
    for continuation in all { continuation.resume() }
  }

  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiting.append($0) }
  }
}

/// A clock the test moves by hand.
final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date

  init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { current = start }

  var now: Date {
    lock.lock()
    defer { lock.unlock() }
    return current
  }

  func advance(_ seconds: TimeInterval) {
    lock.lock()
    current = current.addingTimeInterval(seconds)
    lock.unlock()
  }
}

/// A token provider that counts renewals.
final class FakeTokens: AIPayAccessTokenProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var token: String
  private var renewals = 0
  private let renewable: Bool

  init(_ token: String = "token-abc", renewable: Bool = true) {
    self.token = token
    self.renewable = renewable
  }

  var refreshCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return renewals
  }

  private func current() -> String {
    lock.lock()
    defer { lock.unlock() }
    return token
  }

  private func renew() -> String? {
    lock.lock()
    defer { lock.unlock() }
    guard renewable else { return nil }
    renewals += 1
    token = "token-renewed-\(renewals)"
    return token
  }

  func accessToken() async throws -> String { current() }

  func refreshAfterUnauthorized(rejectedAccessToken: String) async throws -> String? { renew() }
}

/// A token provider whose renewal fails with `error`.
struct FailingRenewal: AIPayAccessTokenProvider {
  let error: any Error
  init(_ error: any Error) { self.error = error }
  func accessToken() async throws -> String { "token-abc" }
  func refreshAfterUnauthorized(rejectedAccessToken: String) async throws -> String? { throw error }
}

/// A token provider whose renewal succeeds, but cancels the calling task first.
struct CancellingRenewal: AIPayAccessTokenProvider {
  func accessToken() async throws -> String { "token-abc" }
  func refreshAfterUnauthorized(rejectedAccessToken: String) async throws -> String? {
    withUnsafeCurrentTask { $0?.cancel() }
    return "token-renewed"
  }
}

func makeClient(
  _ transport: MockTransport, tokens: (any AIPayAccessTokenProvider)? = nil,
  options: AIPayClient.Options = AIPayClient.Options(), sleeps: SleepRecorder = SleepRecorder(),
  clock: TestClock = TestClock()
) -> AIPayClient {
  AIPayClient(
    baseURL: URL(string: "https://api.aipay.test")!, tokenProvider: tokens ?? FakeTokens(), options: options,
    transport: transport,
    environment: AIPayEnvironment(
      now: { clock.now }, sleep: { sleeps.record($0) }, jitterMilliseconds: { 0 }))
}

let basicParams = ChatParams(model: "fake/fake-mini", messages: [.user("hello")])

extension AIPayHTTPRequest {
  func header(_ name: String) -> String? {
    headers.first { $0.key.lowercased() == name.lowercased() }?.value
  }

  var json: JSONValue? { body.flatMap(JSONValue.parse) }

  /// The form fields of an `application/x-www-form-urlencoded` body.
  var form: [String: String] {
    var fields: [String: String] = [:]
    let text = String(decoding: body ?? Data(), as: UTF8.self)
    for pair in text.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
      let name = parts[0].removingPercentEncoding ?? parts[0]
      let value = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
      fields[name] = value
    }
    return fields
  }
}

/// Awaits `body` and returns the error it throws (fails the test when it returns).
func thrownError<T>(
  _ body: () async throws -> T, file: StaticString = #filePath, line: UInt = #line
) async -> (any Error)? {
  do {
    _ = try await body()
    XCTFail("expected an error", file: file, line: line)
    return nil
  } catch {
    return error
  }
}

/// Collects every event of a stream, then the error that ended it (nil when it ended normally).
func collect(_ stream: ChatStream) async -> ([ChatStreamEvent], (any Error)?) {
  var events: [ChatStreamEvent] = []
  do {
    for try await event in stream { events.append(event) }
    return (events, nil)
  } catch {
    return (events, error)
  }
}

extension ChatStreamEvent {
  var kind: String {
    switch self {
    case .delta: return "delta"
    case .audio: return "audio"
    case .images: return "images"
    case .annotations: return "annotations"
    case .toolCalls: return "tool_calls"
    case .refusal: return "refusal"
    case .reasoning: return "reasoning"
    case .logprobs: return "logprobs"
    case .receipt: return "receipt"
    case .replay: return "replay"
    }
  }
}
