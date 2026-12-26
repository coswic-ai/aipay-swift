import Foundation

/// Keyed questions and a text, object, or array state for POST /v1/decisions.
public struct DecisionsParams: Sendable {
  public var model: String
  public var state: JSONValue?
  public var questions: [String: JSONValue]
  public var referenceDate: String?
  public var assets: [String: JSONValue]?
  public var user: String?
  public var sessionId: String?
  public var trace: [String: String]?
  public var provider: ProviderPrivacy?
  public var idempotencyKey: String?
  public var replayKey: String?

  public init(model: String, state: JSONValue? = nil, questions: [String: JSONValue]) {
    self.model = model
    self.state = state
    self.questions = questions
  }

  func body() throws -> Data {
    var body: [String: JSONValue] = ["model": .string(model), "questions": .object(questions)]
    body["state"] = state
    body["reference_date"] = referenceDate.map(JSONValue.string)
    body["assets"] = assets.map(JSONValue.object)
    body["user"] = user.map(JSONValue.string)
    body["session_id"] = sessionId.map(JSONValue.string)
    body["trace"] = trace.map { .object($0.mapValues(JSONValue.string)) }
    body["provider"] = provider?.json
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

public struct DecisionsResponse: Sendable {
  public let model: String
  public let answers: [String: JSONValue]?
  public let usage: JSONValue?
  public let receiptOnly: Bool
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let raw: JSONValue
  public var truncated: Bool? { raw["truncated"]?.boolValue }
  public var stateText: String? { raw["state_text"]?.stringValue }

  init(_ value: JSONValue, keys: RequestKeys, expected: Set<String>) throws {
    let reply = try RankingReply(value, operation: "ai_decisions")
    model = reply.model
    receiptOnly = reply.receiptOnly
    aipay = reply.aipay
    requestKeys = keys
    usage = reply.usage
    raw = value
    if receiptOnly {
      answers = nil
    } else {
      guard let rows = value["answers"]?.objectValue, Set(rows.keys) == expected,
        rows.values.allSatisfy({ $0["type"]?.stringValue != nil }),
        let input = usage?["input_tokens"]?.intValue, input >= 0,
        let output = usage?["output_tokens"]?.intValue, output >= 0
      else { throw InvalidRankingResponse() }
      answers = rows
    }
  }
}

extension AIPayClient {
  public var decisions: Decisions { Decisions(core: core) }

  public struct Decisions: Sendable {
    let core: ClientCore

    public func create(_ params: DecisionsParams) async throws -> DecisionsResponse {
      let expected = Set(params.questions.keys)
      return try await core.sendRanking(
        .decisions, body: params.body(), model: params.model, idempotencyKey: params.idempotencyKey,
        replayKey: params.replayKey
      ) { try DecisionsResponse($0, keys: $1, expected: expected) }
    }
  }
}
