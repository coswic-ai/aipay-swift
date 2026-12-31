import Foundation
import XCTest

@testable import AIPay

private let id = #"c5ef61b0-387e-42fb-968f-69304ff0182f"#
private let wave =
  #"{"model":"studio/text:batch","endpoint":"/v1/chat/completions","completion_window":"24h","requests":[{"custom_id":"row-1","body":{"messages":[{"role":"user","content":"hello"}],"max_tokens":99,"temperature":0,"top_p":1,"top_k":10,"min_p":0.1,"top_a":0.2,"frequency_penalty":0.1,"presence_penalty":0.1,"repetition_penalty":1,"seed":0,"stop":["end"],"logit_bias":{"0":-1},"reasoning":{"effort":"high"},"include_reasoning":false,"verbosity":"low","response_format":{"type":"json_object"},"structured_outputs":true,"tools":[{"type":"function","function":{"name":"example","parameters":{"type":"object","properties":{}}}}],"tool_choice":"auto","strict_tool_schemas":true,"parallel_tool_calls":false,"logprobs":true,"top_logprobs":1}},{"custom_id":"row-2","body":{"messages":[{"role":"user","content":"第二筆"}],"max_tokens":7,"reasoning_effort":"minimal"}}]}"#
private let pending =
  #"{"object":"batch","id":"c5ef61b0-387e-42fb-968f-69304ff0182f","model":"studio/text:batch","endpoint":"/v1/chat/completions","completion_window":"24h","maximum_completion_seconds":345600,"maximum_hold_seconds":356400,"created_at":1,"polling_url":"https://never.invalid/path","status":"validating","request_counts":{"total":2,"completed":0,"failed":0},"aipay":{"operation":"ai_batch","usage_event_id":"c5ef61b0-387e-42fb-968f-69304ff0182f","request_id":"req"}}"#
private let done =
  #"{"object":"batch","id":"c5ef61b0-387e-42fb-968f-69304ff0182f","model":"studio/text:batch","endpoint":"/v1/chat/completions","completion_window":"24h","maximum_completion_seconds":345600,"maximum_hold_seconds":356400,"created_at":1,"polling_url":"https://never.invalid/path","status":"completed","request_counts":{"total":2,"completed":1,"failed":1},"aipay":{"operation":"ai_batch","usage_event_id":"c5ef61b0-387e-42fb-968f-69304ff0182f","request_id":"req","currency":"USD","cost_uusd":"13","batch_tier_after_prompt_tokens":[0,256]},"delivered":1,"missing":0,"partial":true,"expires_at":2345678901,"results_url":"https://never.invalid"}"#
private let page =
  #"{"object":"list","batch_id":"c5ef61b0-387e-42fb-968f-69304ff0182f","data":[{"index":0,"custom_id":"row-1","response":{"status_code":200,"body":{"object":"chat.completion","model":"studio/text:batch","choices":[{"index":0,"message":{"role":"assistant","content":"hello"},"finish_reason":"stop"}],"usage":{"prompt_tokens":3,"completion_tokens":1,"total_tokens":4}}},"error":null,"aipay":{"display_share_uusd":"13"}}],"has_more":true,"next_cursor":"1","expires_at":2345678901}"#
private let end =
  #"{"object":"list","batch_id":"c5ef61b0-387e-42fb-968f-69304ff0182f","data":[{"index":1,"custom_id":"row-2","response":null,"error":{"code":"request_failed","message":"No charge."},"aipay":{"display_share_uusd":null}}],"has_more":false,"next_cursor":null,"expires_at":2345678901}"#

private func batchParams() throws -> BatchParams {
  let obj = try XCTUnwrap(JSONValue.parse(Data(wave.utf8)))
  let rows = try XCTUnwrap(obj["requests"]?.arrayValue)
  let first = BatchRequest(customID: "row-1", body: try XCTUnwrap(rows[0]["body"]?.objectValue))
  let second = try BatchRequest(
    customID: "row-2", messages: [.user("第二筆")],
    maxTokens: 7, parameters: ["reasoning_effort": .string("minimal")])
  return BatchParams(model: "studio/text:batch", requests: [first, second], idempotencyKey: "once")
}

final class BatchTests: XCTestCase {
  func testReservation() {
    let info = BatchInfo(raw: .object([
      "maximum_completion_seconds": .number(345600), "maximum_hold_seconds": .number(356400),
      "reservation": .object(["charge_cap": .string("batch_hold")])
    ]))
    XCTAssertEqual(info.maximumCompletionSeconds, 345600)
    XCTAssertEqual(info.maximumHoldSeconds, 356400)
    XCTAssertNil(BatchInfo(raw: .object([:])).maximumHoldSeconds)
    XCTAssertEqual(info.reservation?["charge_cap"]?.stringValue, "batch_hold")
  }

  func testInlineFieldsReceiptAndPages() async throws {
    let http = MockTransport([
      { jsonResponse(202, pending) }, { jsonResponse(200, done) },
      { jsonResponse(200, page) }, { jsonResponse(200, end) },
    ])
    let client = makeClient(http, options: .init(autoReplayKey: true))
    let job = try await client.batches.create(batchParams())
    XCTAssertEqual(job.requestKeys?.idempotencyKey, "once")
    XCTAssertEqual(job.status, .validating)
    XCTAssertEqual(job.maximumCompletionSeconds, 345600)
    XCTAssertEqual(job.maximumHoldSeconds, 356400)
    XCTAssertNil(job.aipay.costUUsd)
    let sent = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(sent.body)), JSONValue.parse(Data(wave.utf8)))
    XCTAssertEqual(sent.headers["Idempotency-Key"], "once")
    XCTAssertNil(sent.headers["Replay-Key"])
    let ready = try await client.batches.retrieve(job.id)
    XCTAssertEqual(ready.maximumHoldSeconds, 356400)
    XCTAssertEqual(ready.aipay.costUUsd, "13")
    XCTAssertEqual(ready.aipay.batchTierAfterPromptTokens, [0, 256])
    XCTAssertEqual(ready.partial, true)
    XCTAssertEqual(ready.completed, 1)
    XCTAssertEqual(ready.failed, 1)
    let first = try await client.batches.results(id, limit: 1)
    XCTAssertEqual(first.data.first?.customID, "row-1")
    XCTAssertEqual(first.data.first?.body?["model"]?.stringValue, ready.model)
    XCTAssertEqual(first.data.first?.displayShareUUsd, "13")
    XCTAssertEqual(first.nextCursor, "1")
    let last = try await client.batches.results(id, cursor: first.nextCursor)
    XCTAssertNil(last.data.first?.body)
    XCTAssertEqual(last.data.first?.error?["code"]?.stringValue, "request_failed")
    XCTAssertFalse(last.hasMore)
    XCTAssertEqual(http.requests.map(\.method), ["POST", "GET", "GET", "GET"])
    XCTAssertEqual(
      http.requests.map(\.url.path),
      [
        "/v1/batches", "/v1/batches/\(id)",
        "/v1/batches/\(id)/results", "/v1/batches/\(id)/results",
      ])
    XCTAssertEqual(http.requests[2].url.query, "limit=1")
    XCTAssertEqual(http.requests[3].url.query, "cursor=1")
    for request in http.requests {
      XCTAssertEqual(request.headers["Authorization"], "Bearer token-abc")
      XCTAssertEqual(request.url.host, "api.aipay.test")
    }
  }

  func testRejectBadIDsAndLoopingPages() async throws {
    let loop = page.replacingOccurrences(of: #""next_cursor":"1""#, with: #""next_cursor":"0""#)
    let http = MockTransport([{ jsonResponse(200, loop) }])
    let client = makeClient(http)
    do {
      _ = try await client.batches.retrieve("https://never.invalid")
      XCTFail()
    } catch { XCTAssertTrue(http.requests.isEmpty) }
    do {
      _ = try await client.batches.results(id, cursor: "0&x=1")
      XCTFail()
    } catch { XCTAssertTrue(http.requests.isEmpty) }
    do {
      _ = try await client.batches.results(id, limit: 0)
      XCTFail()
    } catch { XCTAssertTrue(http.requests.isEmpty) }
    do {
      _ = try await client.batches.results(id)
      XCTFail()
    } catch { XCTAssertEqual(http.requests.count, 1) }
  }

  func testNoSecondChargeAndRecoverableKey() async throws {
    for invalid in [
      done.replacingOccurrences(of: "cost_uusd", with: "other"),
      pending.replacingOccurrences(of: "studio/text", with: "other/model"),
    ] {
      let http = MockTransport([{ jsonResponse(202, invalid) }])
      do {
        _ = try await makeClient(http).batches.create(batchParams())
        XCTFail()
      } catch { XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "once") }
      XCTAssertEqual(http.requests.count, 1)
    }
  }
}
