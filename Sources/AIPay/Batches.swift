import Foundation

/// One inline text item. The body goes to AI Pay unchanged, including false and zero.
public struct BatchRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public let customID: String
  public let body: [String: JSONValue]
  public var description: String { "BatchRequest(<redacted>)" }
  public var debugDescription: String { description }

  public init(customID: String, body: [String: JSONValue]) {
    self.customID = customID
    self.body = body
  }

  /// Use the model's advertised parameters, for example ["reasoning_effort": .string("low")].
  public init(
    customID: String, messages: [ChatMessage], maxTokens: Int, parameters: [String: JSONValue] = [:]
  ) throws {
    guard parameters["messages"] == nil, parameters["max_tokens"] == nil,
      let messagesValue = JSONValue.parse(try JSONEncoder().encode(messages))
    else { throw MediaError.invalidInput }
    var body = parameters
    body["messages"] = messagesValue
    body["max_tokens"] = .number(Double(maxTokens))
    self.init(customID: customID, body: body)
  }
}

public struct BatchParams: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public var model: String
  public var requests: [BatchRequest]
  public var endpoint: String
  public var completionWindow: String
  public var idempotencyKey: String?
  public var description: String { "BatchParams(\(requests.count) requests)" }
  public var debugDescription: String { description }

  public init(
    model: String, requests: [BatchRequest], endpoint: String = "/v1/chat/completions",
    completionWindow: String = "24h", idempotencyKey: String? = nil
  ) {
    self.model = model
    self.requests = requests
    self.endpoint = endpoint
    self.completionWindow = completionWindow
    self.idempotencyKey = idempotencyKey
  }

  func body() throws -> Data {
    let payload: [String: JSONValue] = [
      "model": .string(model), "endpoint": .string(endpoint),
      "completion_window": .string(completionWindow),
      "requests": .array(
        requests.map {
          .object(["custom_id": .string($0.customID), "body": .object($0.body)])
        }),
    ]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(payload)
  }
}

public struct BatchInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var maximumCompletionSeconds: Int? { raw["maximum_completion_seconds"]?.intValue }
  public var maximumHoldSeconds: Int? { raw["maximum_hold_seconds"]?.intValue }
  public var maxRequests: Int? { raw["max_requests"]?.intValue }
  public var maximumBodyBytes: Int? { raw["maximum_body_bytes"]?.intValue }
  public var reservation: JSONValue? { raw["reservation"] }
  public var maximumPromptTokensPerRequest: Int? {
    raw["maximum_prompt_tokens_per_request"]?.intValue
  }
  public var maximumOutputTokensPerRequest: Int? {
    raw["maximum_output_tokens_per_request"]?.intValue
  }
  public var resultRetentionSeconds: Int? { raw["result_retention_seconds"]?.intValue }
  public var supportedParameters: [String] { raw["supported_parameters"]?.stringArray ?? [] }
  public var requiredParameters: [String] { raw["required_parameters"]?.stringArray ?? [] }
  public var reasoningMandatory: Bool? { raw["reasoning_mandatory"]?.boolValue }
  public var supportedReasoningEfforts: [String]? {
    raw["supported_reasoning_efforts"]?.stringArray
  }
  public var cacheWriteTTLs: [String] { raw["cache_write_ttls"]?.stringArray ?? [] }
  public var priceTiersPerRequest: [JSONValue] { raw["price_tiers_per_request"]?.arrayValue ?? [] }
}

extension ModelInfo {
  public var batch: BatchInfo? {
    guard let value = raw["aipay"]?["batch"], value.objectValue != nil else { return nil }
    return BatchInfo(raw: value)
  }
}

public enum BatchStatus: String, Sendable {
  case validating
  case inProgress = "in_progress"
  case finalizing, cancelling, cancelled, completed, failed, expired
}

public struct BatchJob: Sendable, Identifiable {
  public let id: String
  public let status: BatchStatus
  public let model: String
  public let total: Int
  public let completed: Int
  public let failed: Int
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys?
  public let raw: JSONValue
  public var maximumCompletionSeconds: Int? { raw["maximum_completion_seconds"]?.intValue }
  public var maximumHoldSeconds: Int? { raw["maximum_hold_seconds"]?.intValue }
  public var delivered: Int? { raw["delivered"]?.intValue }
  public var missing: Int? { raw["missing"]?.intValue }
  public var partial: Bool? { raw["partial"]?.boolValue }
  public var expiresAt: Int? { raw["expires_at"]?.intValue }
}

public struct BatchResult: Sendable {
  public let index: Int
  public let customID: String
  public let body: JSONValue?
  public let error: JSONValue?
  /// Informational share of a single batch charge.
  public let displayShareUUsd: String?
  public let raw: JSONValue
}

public struct BatchPage: Sendable {
  public let batchID: String
  public let data: [BatchResult]
  public let nextCursor: String?
  public var hasMore: Bool { nextCursor != nil }
  public let expiresAt: Int
  public let raw: JSONValue
}

private func validBatchID(_ id: String) -> Bool {
  id.utf8.count == 36 && UUID(uuidString: id)?.uuidString.lowercased() == id
}

private func batchCursor(_ text: String) -> Int? {
  guard (1...3).contains(text.utf8.count), isDigits(text), let value = Int(text),
    String(value) == text
  else { return nil }
  return value
}

private func checkBatchResponse(_ response: AIPayHTTPResponse, _ keys: RequestKeys?) async throws {
  if !(200..<300).contains(response.status) {
    let data = try? await response.collectBody(limit: 2 * 1024 * 1024)
    throw errorFromEnvelope(
      status: response.status, body: data.flatMap(JSONValue.parse), requestKeys: keys)
  }
}

private func decodeBatch(
  _ response: AIPayHTTPResponse, keys: RequestKeys? = nil, model: String? = nil, id: String? = nil
) async throws -> BatchJob {
  try await checkBatchResponse(response, keys)
  do {
    let data = try await response.collectBody(limit: 2 * 1024 * 1024)
    guard let value = JSONValue.parse(data), value["object"]?.stringValue == "batch",
      let jobID = value["id"]?.stringValue, validBatchID(jobID), id == nil || jobID == id,
      let name = value["model"]?.stringValue, name.hasSuffix(":batch"),
      model == nil || model == name,
      let text = value["status"]?.stringValue, let status = BatchStatus(rawValue: text),
      (value["created_at"]?.intValue ?? 0) > 0, value["polling_url"]?.stringValue != nil,
      value["endpoint"]?.stringValue == "/v1/chat/completions",
      value["completion_window"]?.stringValue == "24h",
      let counts = value["request_counts"], let total = counts["total"]?.intValue, total > 0,
      let completed = counts["completed"]?.intValue, (0...total).contains(completed),
      let failed = counts["failed"]?.intValue, (0...(total - completed)).contains(failed),
      let block = value["aipay"], block["operation"]?.stringValue == "ai_batch",
      block["usage_event_id"]?.stringValue == jobID,
      block["request_id"]?.stringValue?.isEmpty == false
    else { throw MediaError.invalidResponse }
    let receipt = AIPayReceipt(json: block)
    if status == .completed || block["cost_uusd"] != nil {
      guard let cost = receipt.costUUsd, isDigits(cost), receipt.currency == "USD"
      else { throw MediaError.invalidResponse }
    }
    if status == .completed {
      guard completed > 0, completed == total - failed,
        value["delivered"]?.intValue == completed, value["partial"]?.boolValue != nil,
        (value["missing"]?.intValue ?? -1) >= 0, (value["expires_at"]?.intValue ?? 0) > 0,
        value["results_url"]?.stringValue != nil
      else { throw MediaError.invalidResponse }
    }
    return BatchJob(
      id: jobID, status: status, model: name, total: total, completed: completed,
      failed: failed, aipay: receipt, requestKeys: keys, raw: value)
  } catch {
    throw AIPayTransportError(
      phase: .response, status: response.status, underlying: error, requestKeys: keys)
  }
}

private func decodeBatchPage(_ value: JSONValue, id: String, start: Int, limit: Int) throws
  -> BatchPage
{
  guard value["object"]?.stringValue == "list", value["batch_id"]?.stringValue == id,
    let expires = value["expires_at"]?.intValue, expires > 0,
    let rows = value["data"]?.arrayValue, rows.count <= limit,
    let more = value["has_more"]?.boolValue, let next = value["next_cursor"]
  else { throw MediaError.invalidResponse }
  var data: [BatchResult] = []
  var previous = start - 1
  for row in rows {
    guard let index = row["index"]?.intValue, index > previous,
      let customID = row["custom_id"]?.stringValue, !customID.isEmpty,
      let response = row["response"], let error = row["error"],
      let share = row["aipay"]?["display_share_uusd"]
    else { throw MediaError.invalidResponse }
    previous = index
    if response == .null {
      guard share == .null, error["code"]?.stringValue != nil, error["message"]?.stringValue != nil
      else { throw MediaError.invalidResponse }
    } else {
      guard error == .null, response["status_code"]?.intValue == 200,
        let body = response["body"], body["object"]?.stringValue == "chat.completion",
        body["model"]?.stringValue != nil, body["choices"]?.arrayValue?.isEmpty == false,
        body["usage"]?.objectValue != nil, let amount = share.stringValue, isDigits(amount)
      else { throw MediaError.invalidResponse }
    }
    data.append(
      BatchResult(
        index: index, customID: customID, body: response["body"],
        error: error == .null ? nil : error, displayShareUUsd: share.stringValue, raw: row))
  }
  if more {
    guard !rows.isEmpty, let text = next.stringValue, let offset = batchCursor(text),
      offset > previous
    else { throw MediaError.invalidResponse }
  } else if next != .null {
    throw MediaError.invalidResponse
  }
  return BatchPage(
    batchID: id, data: data, nextCursor: next.stringValue, expiresAt: expires, raw: value)
}

extension AIPayClient {
  public var batches: Batches { Batches(core: core) }

  public struct Batches: Sendable {
    let core: ClientCore

    /// Submit once. Keep the same key and body to recover after a lost response.
    public func create(_ params: BatchParams) async throws -> BatchJob {
      try core.checkBaseURL()
      let key = params.idempotencyKey ?? AIPayCrypto.randomUUID()
      guard (1...200).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) })
      else { throw MediaError.invalidKeys }
      let keys = RequestKeys(idempotencyKey: key, replayKey: nil)
      let response = try await core.sendMedia("/v1/batches", body: params.body(), keys: keys)
      let model = params.model.hasSuffix(":batch") ? params.model : params.model + ":batch"
      return try await decodeBatch(response, keys: keys, model: model)
    }

    private func get(_ id: String, suffix: String = "") async throws -> AIPayHTTPResponse {
      try core.checkBaseURL()
      guard validBatchID(id) else { throw MediaError.invalidInput }
      let token = try await core.tokenProvider.accessToken()
      try Task.checkCancellation()
      return try await core.transport.send(
        AIPayHTTPRequest(
          method: "GET", url: core.url("/v1/batches/\(id)\(suffix)"),
          headers: [
            "Authorization": "Bearer \(token)", "Accept": "application/json",
            "Accept-Encoding": "identity", "Cache-Control": "no-store",
          ]))
    }

    public func retrieve(_ id: String) async throws -> BatchJob {
      try await decodeBatch(get(id), id: id)
    }

    public func results(_ id: String, cursor: String? = nil, limit: Int? = nil) async throws
      -> BatchPage
    {
      var query: [String] = []
      guard let start = batchCursor(cursor ?? "0"), (1...100).contains(limit ?? 20)
      else { throw MediaError.invalidInput }
      if let cursor { query.append("cursor=\(cursor)") }
      if let limit { query.append("limit=\(limit)") }
      let suffix = "/results" + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
      let response = try await get(id, suffix: suffix)
      try await checkBatchResponse(response, nil)
      do {
        let data = try await response.collectBody(limit: 13 * 1024 * 1024)
        guard let value = JSONValue.parse(data) else { throw MediaError.invalidResponse }
        return try decodeBatchPage(value, id: id, start: start, limit: limit ?? 20)
      } catch {
        throw AIPayTransportError(
          phase: .response, status: response.status, underlying: error, requestKeys: nil)
      }
    }
  }
}
