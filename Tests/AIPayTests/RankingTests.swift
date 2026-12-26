import Foundation
import XCTest

@testable import AIPay

private let wantDecisions = #"{"model":"vendor/model","user":"u","session_id":"s","trace":{"trace_id":"trace"},"provider":{"zdr":true,"data_collection":"deny"},"state":{"text":"Blue, 36 pages."},"questions":{"pages":{"type":"extract_number","criteria":{"integer":true}}},"assets":{"page":{"type":"document","format":"pdf","data_base64":"YWJj"}},"reference_date":"2026-12-25"}"#
private let wantRerank = #"{"model":"vendor/model","user":"u","session_id":"s","trace":{"trace_id":"trace"},"provider":{"zdr":true,"data_collection":"deny"},"query":"blue","documents":["red",{"text":"blue"}],"top_n":1}"#
private let decisionResult = #"{"id":"gen-ranking","model":"vendor/model","provider":"Example","usage":{"input_tokens":130,"output_tokens":3,"passes":3},"answers":{"pages":{"type":"extract_number","value":36}},"aipay":{"usage_event_id":"evt","cost_uusd":"13","currency":"USD","request_id":"req","operation":"ai_decisions"}}"#
private let rankResult = #"{"id":"gen-ranking","model":"vendor/model","provider":"Example","usage":{"search_units":1},"results":[{"index":1,"relevance_score":0.75,"document":{"text":"blue"}}],"aipay":{"usage_event_id":"evt","cost_uusd":"13","currency":"USD","request_id":"req","operation":"ai_rerank"}}"#
private let decisionReceipt = #"{"model":"vendor/model","object":"aipay.receipt","aipay":{"usage_event_id":"evt","cost_uusd":"13","currency":"USD","request_id":"req","operation":"ai_decisions","replayed":true,"receipt_only":true,"note":"Saved."}}"#
private let rankReceipt = #"{"model":"vendor/model","object":"aipay.receipt","aipay":{"usage_event_id":"evt","cost_uusd":"13","currency":"USD","request_id":"req","operation":"ai_rerank","replayed":true,"receipt_only":true,"note":"Saved."}}"#
private let brokenRank = #"{"id":"gen-ranking","model":"vendor/model","provider":"Example","usage":{"search_units":1},"results":[{"index":1,"relevance_score":0.75,"document":{"text":"blue"}},{"index":1,"relevance_score":0.75,"document":{"text":"blue"}}],"aipay":{"usage_event_id":"evt","cost_uusd":"13","currency":"USD","request_id":"req","operation":"ai_rerank"}}"#
private let badDecision = #"{"id":"gen-ranking","model":"vendor/model","provider":"Example","usage":{"input_tokens":130,"output_tokens":3,"passes":3},"answers":{},"aipay":{"usage_event_id":"evt","cost_uusd":"13","currency":"USD","request_id":"req","operation":"ai_decisions"}}"#

private func questions() -> DecisionsParams {
  var p = DecisionsParams(
    model: "vendor/model", state: ["text": "Blue, 36 pages."],
    questions: ["pages": ["type": "extract_number", "criteria": ["integer": true]]])
  p.assets = ["page": ["type": "document", "format": "pdf", "data_base64": "YWJj"]]
  p.referenceDate = "2026-12-25"
  p.trace = ["trace_id": "trace"]
  p.user = "u"
  p.sessionId = "s"
  p.provider = .zeroDataRetentionAndDenyCollection
  return p
}

private func ranking() -> RerankParams {
  var p = RerankParams(model: "vendor/model", query: "blue", documents: ["red", ["text": "blue"]], topN: 1)
  p.trace = ["trace_id": "trace"]
  p.user = "u"
  p.sessionId = "s"
  p.provider = .zeroDataRetentionAndDenyCollection
  return p
}

final class RankingTests: XCTestCase {
  func testImageInputForms() {
    let info = RankingInfo(raw: ["image_inputs": ["state", "judgment_assets"]])
    XCTAssertEqual(info.imageInputs, ["state", "judgment_assets"])
    XCTAssertNil(RankingInfo(raw: [:]).imageInputs)
  }

  func testDecisions() async throws {
    let http = MockTransport([{ jsonResponse(200, decisionResult) }])
    let value = try await makeClient(http, options: .init(autoReplayKey: true)).decisions.create(questions())
    let req = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(req.url.path, "/v1/decisions")
    XCTAssertEqual(req.method, "POST")
    XCTAssertNil(req.headers["Anthropic-Version"])
    XCTAssertEqual(req.headers["Authorization"], "Bearer token-abc")
    XCTAssertEqual(req.headers["Idempotency-Key"], value.requestKeys.idempotencyKey)
    XCTAssertEqual(req.headers["Replay-Key"], try XCTUnwrap(value.requestKeys.replayKey))
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(req.body)), JSONValue.parse(Data(wantDecisions.utf8)))
    XCTAssertEqual(value.usage?["passes"], 3)
    XCTAssertEqual(value.answers?["pages"]?["value"], 36)
    XCTAssertEqual(value.aipay.costUUsd, "13")
  }

  func testRerank() async throws {
    for unit in ["search_units", "total_tokens"] {
      let data = rankResult.replacingOccurrences(of: "search_units", with: unit)
      let http = MockTransport([{ jsonResponse(200, data) }])
      let value = try await makeClient(http).rerank.create(ranking())
      let req = try XCTUnwrap(http.requests.first)
      XCTAssertEqual(req.url.path, "/v1/rerank")
      XCTAssertEqual(JSONValue.parse(try XCTUnwrap(req.body)), JSONValue.parse(Data(wantRerank.utf8)))
      XCTAssertEqual(value.results?.first?.index, 1)
      XCTAssertEqual(value.results?.first?.relevanceScore, 0.75)
      XCTAssertEqual(value.results?.first?.document["text"], "blue")
      XCTAssertEqual(value.usage?[unit], 1)
    }
  }

  func testReceiptOnly() async throws {
    let http = MockTransport([{ jsonResponse(200, decisionReceipt) }, { jsonResponse(200, rankReceipt) }])
    let client = makeClient(http)
    let d = try await client.decisions.create(questions())
    let r = try await client.rerank.create(ranking())
    XCTAssertTrue(d.receiptOnly)
    XCTAssertNil(d.answers)
    XCTAssertTrue(r.receiptOnly)
    XCTAssertNil(r.results)
    XCTAssertEqual(r.aipay.usageEventId, "evt")
  }

  func testLostAnswerOrDuplicateIndexKeepsKeys() async throws {
    for payload in [badDecision, brokenRank, decisionResult] {
      let http = MockTransport([{ jsonResponse(200, payload) }])
      do {
        if payload == badDecision {
          _ = try await makeClient(http).decisions.create(questions())
        } else {
          var p = ranking()
          p.topN = 2
          _ = try await makeClient(http).rerank.create(p)
        }
        XCTFail("unexpected response")
      } catch {
        XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, http.requests.first?.headers["Idempotency-Key"])
      }
      XCTAssertEqual(http.requests.count, 1)
    }
  }
}
