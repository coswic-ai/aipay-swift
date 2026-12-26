import Foundation

/// Use text strings or JSON document objects. Indices refer to the original array.
public struct RerankParams: Sendable {
  public var model: String
  public var query: String
  public var documents: [JSONValue]
  public var topN: Int?
  public var user: String?
  public var sessionId: String?
  public var trace: [String: String]?
  public var provider: ProviderPrivacy?
  public var idempotencyKey: String?
  public var replayKey: String?

  public init(model: String, query: String, documents: [JSONValue], topN: Int? = nil) {
    self.model = model
    self.query = query
    self.documents = documents
    self.topN = topN
  }

  func body() throws -> Data {
    var body: [String: JSONValue] = [
      "model": .string(model), "query": .string(query), "documents": .array(documents),
    ]
    if let topN {
      guard let number = Double(exactly: topN), (1...9_007_199_254_740_991).contains(topN)
      else { throw InvalidRankingResponse() }
      body["top_n"] = .number(number)
    }
    body["user"] = user.map(JSONValue.string)
    body["session_id"] = sessionId.map(JSONValue.string)
    body["trace"] = trace.map { .object($0.mapValues(JSONValue.string)) }
    body["provider"] = provider?.json
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

public struct RerankItem: Sendable, Equatable {
  public let index: Int
  public let relevanceScore: Double
  public let document: JSONValue
}

public struct RerankResponse: Sendable {
  public let model: String
  public let results: [RerankItem]?
  public let usage: JSONValue?
  public let receiptOnly: Bool
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let raw: JSONValue

  init(_ value: JSONValue, keys: RequestKeys, count: Int, expected: Int) throws {
    let reply = try RankingReply(value, operation: "ai_rerank")
    model = reply.model
    receiptOnly = reply.receiptOnly
    aipay = reply.aipay
    requestKeys = keys
    raw = value
    usage = reply.usage
    if receiptOnly {
      results = nil
    } else {
      guard let rows = value["results"]?.arrayValue, rows.count == expected,
        let units = usage?["search_units"]?.intValue ?? usage?["total_tokens"]?.intValue, units >= 0
      else { throw InvalidRankingResponse() }
      var seen = Set<Int>()
      results = try rows.map { row in
        guard let index = row["index"]?.intValue, (0..<count).contains(index),
          seen.insert(index).inserted, let score = row["relevance_score"]?.doubleValue,
          score.isFinite, let doc = row["document"], doc.objectValue != nil
        else { throw InvalidRankingResponse() }
        return RerankItem(index: index, relevanceScore: score, document: doc)
      }
    }
  }
}

extension AIPayClient {
  public var rerank: Rerank { Rerank(core: core) }

  public struct Rerank: Sendable {
    let core: ClientCore

    public func create(_ params: RerankParams) async throws -> RerankResponse {
      let count = params.documents.count
      let expected = min(params.topN ?? count, count)
      return try await core.sendRanking(
        .rerank, body: params.body(), model: params.model, idempotencyKey: params.idempotencyKey,
        replayKey: params.replayKey
      ) { try RerankResponse($0, keys: $1, count: count, expected: expected) }
    }
  }
}
