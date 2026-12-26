import Foundation

/// Limits and tested inputs for a Decisions or Rerank model. Check isAvailable separately.
public struct RankingInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var billing: String? { raw["billing"]?.stringValue }
  public var maximumItems: Int? { raw["maximum_items"]?.intValue }
  public var contextTokens: Int? { raw["context_tokens"]?.intValue }
  public var imageInputs: [String]? { raw["image_inputs"]?.stringArray }
  public var questionTypes: [String]? { raw["question_types"]?.stringArray }
  public var fixedQuestion: JSONValue? { raw["fixed_question"] }
  public var cachedInput: Bool? { raw["cached_input"]?.boolValue }
  public var paidOutput: Bool? { raw["paid_output"]?.boolValue }
}

extension ModelInfo {
  public var ranking: RankingInfo? {
    guard let value = raw["aipay"]?["ranking"], value.objectValue != nil else { return nil }
    return RankingInfo(raw: value)
  }
}

struct InvalidRankingResponse: Error {}

/// Only a settled receipt may omit the answers/documents. Never treat a malformed
/// success as permission to send another paid request.
struct RankingReply {
  let aipay: AIPayReceipt
  let model: String
  let receiptOnly: Bool
  let usage: JSONValue?

  init(_ value: JSONValue, operation: String) throws {
    guard let model = value["model"]?.stringValue,
      let receipt = generationReceipt(value["aipay"]),
      value["aipay"]?["operation"]?.stringValue == operation
    else { throw InvalidRankingResponse() }
    self.model = model
    aipay = receipt
    receiptOnly = value["object"] == "aipay.receipt"
    if receiptOnly {
      guard value["aipay"]?["replayed"] == true, value["aipay"]?["receipt_only"] == true,
        value["aipay"]?["note"]?.stringValue != nil, value["answers"] == nil, value["results"] == nil
      else { throw InvalidRankingResponse() }
      usage = nil
    } else {
      guard value["object"] == nil, value["aipay"]?["receipt_only"] != true,
        value["id"]?.stringValue?.isEmpty == false, value["provider"]?.stringValue != nil,
        let raw = value["usage"], raw.objectValue != nil
      else { throw InvalidRankingResponse() }
      usage = raw
    }
  }
}

extension ClientCore {
  func sendRanking<Value: Sendable>(
    _ endpoint: GenerationEndpoint, body: Data, model: String, idempotencyKey: String?,
    replayKey: String?, decode: @Sendable (JSONValue, RequestKeys) throws -> Value
  ) async throws -> Value {
    let reply = try await sendGeneration(
      endpoint, body: body, model: model, stream: false, idempotencyKey: idempotencyKey,
      replayKey: replayKey, limits: SentOutputLimits(maxTokens: nil, maxCompletionTokens: nil),
      decode: decode)
    switch reply {
    case .document(let result): return result
    case .events(_, let keys):
      throw AIPayTransportError(
        phase: .response, underlying: UnexpectedEventStream(), requestKeys: keys)
    }
  }
}
