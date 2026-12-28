import Foundation

func generationReceipt(_ json: JSONValue?) -> AIPayReceipt? {
  guard let json else { return nil }
  let bill = AIPayReceipt(json: json)
  guard let cost = bill.costUUsd, isDigits(cost), bill.usageEventId?.isEmpty == false,
    bill.requestId?.isEmpty == false, bill.currency == "USD" else {
    return nil
  }
  return bill
}

enum GenerationEndpoint: String, Sendable {
  case messages = "/v1/messages"
  case responses = "/v1/responses"
  case decisions = "/v1/decisions"
  case rerank = "/v1/rerank"
}

enum GenerationReply<Value: Sendable>: Sendable {
  case events(AsyncThrowingStream<Data, any Error>, RequestKeys)
  case document(Value)
}

private struct InvalidGenerationReply: Error {}

extension ClientCore {
  /// One HTTP request. Never change the payload or retry after an ambiguous outcome.
  func sendGeneration<Value: Sendable>(
    _ endpoint: GenerationEndpoint, body: Data, model: String, candidates: Set<String>? = nil, stream: Bool,
    idempotencyKey: String?, replayKey: String?, limits: SentOutputLimits,
    decode: @Sendable (JSONValue, RequestKeys) throws -> Value
  ) async throws -> GenerationReply<Value> {
    try checkBaseURL()
    let id = idempotencyKey ?? AIPayCrypto.randomUUID()
    let replay = replayKey ?? (options.autoReplayKey ? generateReplayKey() : nil)
    guard (1...200).contains(id.utf8.count), id.utf8.allSatisfy({ (33...126).contains($0) })
    else { throw MediaError.invalidKeys }
    if let replay {
      guard (24...200).contains(replay.utf8.count), Set(replay.utf8).count >= 12,
        replay.utf8.allSatisfy({ (33...126).contains($0) }) else { throw MediaError.invalidKeys }
    }
    let keys = RequestKeys(
      idempotencyKey: id, replayKey: replay,
      sentOutputLimits: limits)
    let token = try await self.tokenProvider.accessToken()
    var headers = [
      "Authorization": "Bearer \(token)", "Content-Type": "application/json",
      "Idempotency-Key": id,
    ]
    if endpoint == .messages { headers["Anthropic-Version"] = "2023-06-01" }
    if let replay { headers["Replay-Key"] = replay }
    let request = AIPayHTTPRequest(
      method: "POST", url: url(endpoint.rawValue), headers: headers,
      body: body)
    let response: AIPayHTTPResponse
    do {
      response = try await transport.send(request)
    } catch {
      throw AIPayTransportError(phase: .connection, underlying: error, requestKeys: keys)
    }
    guard (200..<300).contains(response.status) else {
      let data = try? await response.collectBody(limit: 2 * 1024 * 1024)
      throw errorFromEnvelope(status: response.status, body: data.flatMap(JSONValue.parse), requestKeys: keys)
    }
    let mime = response.header("content-type")?.components(separatedBy: ";").first?
      .trimmingCharacters(in: .whitespaces).lowercased()
    if mime == "text/event-stream" {
      return .events(response.body, keys)
    }
    do {
      let data = try await response.collectBody(limit: 16 * 1024 * 1024)
      guard let json = JSONValue.parse(data) else { throw InvalidGenerationReply() }
      guard let actual = json["model"]?.stringValue,
        candidates?.contains(actual) ?? (actual == model),
        (json["aipay"]?["model"]?.stringValue ?? actual) == actual,
        !stream || json["aipay"]?["replayed"] == true else { throw InvalidGenerationReply() }
      return .document(try decode(json, keys))
    } catch {
      throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
    }
  }
}
