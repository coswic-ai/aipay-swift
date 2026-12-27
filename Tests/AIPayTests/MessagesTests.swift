import Foundation
import XCTest

@testable import AIPay

private let counts = #"{"input_tokens":3,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":11}"#
private let bill = #"{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r"}"#
private let original = #"{"type":"message","model":"vendor/model","id":"msg_1","role":"assistant","content":[{"type":"text","text":"甲","citations":[{"cited_text":"甲"}]}],"stop_reason":"end_turn","stop_sequence":null,"usage":\#(counts),"aipay":\#(bill)}"#
private let receiptOnly = #"{"type":"aipay_receipt","id":"msg_1","model":"vendor/model","aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r","replayed":true,"note":"receipt only"}}"#
private let start = #"{"type":"message_start","message":{"type":"message","usage":\#(counts)}}"#
private let openBlock = #"{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}"#
private let change = #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"甲"}}"#
private let closeBlock = #"{"type":"content_block_stop","index":0}"#
private let delta = #"{"type":"message_delta","delta":{"stop_reason":"end_turn","stop_sequence":null},"usage":\#(counts),"aipay":\#(bill)}"#
private let stop = #"{"type":"message_stop"}"#

private func params() -> MessagesParams {
  var p = MessagesParams(model: "vendor/model", messages: [["role": "user", "content": "問題"]], maxTokens: 1024)
  p.system = "Brief"
  p.provider = .zeroDataRetentionAndDenyCollection
  p.cacheControl = ["type": "ephemeral"]
  p.thinking = ["type": "disabled"]
  p.tools = [["name": "x", "input_schema": ["type": "object"]]]
  p.toolChoice = ["type": "auto", "disable_parallel_tool_use": false]
  p.temperature = 0
  p.topP = 0.5
  p.topK = 0
  p.stopSequences = ["END"]
  p.outputConfig = ["effort": "low"]
  p.metadata = ["user_id": nil]
  p.sessionId = "thread-7"
  return p
}

final class MessagesTests: XCTestCase {
  func testTeeKeepsRetentionAndOnlyAcceptsVariantReceipt() async throws {
    let variant = "vendor/model:tee"
    var request = params()
    request.provider = .zeroDataRetentionAndDenyCollection
    request.tee = true
    request.requireParameters = true
    for id in ["vendor/model", variant] {
      request.model = id
      let http = MockTransport([{ jsonResponse(200, original.replacingOccurrences(of: "vendor/model", with: variant)) }])
      let value = try await makeClient(http).messages.create(request)
      XCTAssertEqual(value.model, variant)
      let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
      XCTAssertEqual(body["model"]?.stringValue, id)
      XCTAssertEqual(body["provider"], ["tee":true, "zdr":true, "data_collection":"deny", "require_parameters":true])
    }
    request.model = "vendor/model"
    let http = MockTransport([{ jsonResponse(200, original) }])
    do {
      _ = try await makeClient(http).messages.create(request)
      XCTFail("Unexpected ordinary receipt for a TEE request")
    } catch {
      XCTAssertEqual(http.requests.count, 1)
    }
    XCTAssertEqual(inferenceModel(variant + ":online", tee: true, chat: true), variant)
  }

  func testMessagesWire() async throws {
    let http = MockTransport([{ jsonResponse(200, original) }])
    let value = try await makeClient(http, options: .init(autoReplayKey: true)).messages.create(params())
    let req = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(req.url.path, "/v1/messages")
    XCTAssertEqual(req.method, "POST")
    XCTAssertEqual(req.headers["Anthropic-Version"], "2023-06-01")
    XCTAssertEqual(req.headers["Authorization"], "Bearer token-abc")
    XCTAssertEqual(req.headers["Idempotency-Key"], value.requestKeys.idempotencyKey)
    XCTAssertNotNil(value.requestKeys.replayKey)
    XCTAssertEqual(req.headers["Replay-Key"], value.requestKeys.replayKey)
    XCTAssertEqual(value.requestKeys.sentOutputLimits?.maxTokens, 1024)
    let payload = try XCTUnwrap(req.body.flatMap(JSONValue.parse))
    XCTAssertEqual(payload, [
      "model": "vendor/model", "messages": [["role": "user", "content": "問題"]],
      "max_tokens": 1024, "stream": false, "system": "Brief", "cache_control": ["type":"ephemeral"],
      "thinking": ["type": "disabled"], "tools": [["name": "x", "input_schema": ["type": "object"]]],
      "tool_choice": ["type": "auto", "disable_parallel_tool_use": false],
      "temperature": 0, "top_p": 0.5, "top_k": 0, "stop_sequences": ["END"],
      "provider": ["zdr": true, "data_collection": "deny"],
      "output_config": ["effort": "low"], "metadata": ["user_id": nil],
      "session_id": "thread-7",
    ])
    XCTAssertEqual(value.usage?.cacheReadInputTokens, 11)
    XCTAssertEqual(value.aipay.costUUsd, "17")
    XCTAssertEqual(value.content?.first?["citations"]?.arrayValue?.first?["cited_text"], "甲")
  }

  func testMessagesStream() async throws {
    let body = [start, #"{"type":"ping"}"#, #"{"type":"future_event"}"#, openBlock, change, closeBlock, delta, stop]
      .map { "event: item\r\ndata:\($0)\r\n\r\n" }.joined()
    let http = MockTransport([{
      AIPayHTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"],
                       body: bodyStream(body.utf8.map { Data([$0]) }))
    }])
    let stream = try await makeClient(http).messages.stream(params())
    var events: [MessagesEvent] = []
    for try await event in stream { events.append(event) }
    XCTAssertEqual(events.map(\.type), [
      .messageStart, .contentBlockStart, .contentBlockDelta, .contentBlockStop, .messageDelta, .messageStop,
    ])
    XCTAssertEqual(events[2].delta?["text"], "甲")
    XCTAssertEqual(events[4].usage?.outputTokens, 5)
    XCTAssertEqual(events[4].aipay?.usageEventId, "u1")
    XCTAssertNil(stream.requestKeys.replayKey)
    XCTAssertEqual(http.requests.first?.body.flatMap(JSONValue.parse)?["stream"], true)
  }

  func testTruncatedToolStreamRetainsReceipt() async throws {
    let body = [
      start,
      #"{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","id":"a","name":"x","input":{}}}"#,
      #"{"type":"content_block_delta","index":0,"delta":{"type":"input_json_delta","partial_json":"{\"city\":\"San Fr"}}"#,
      closeBlock, delta.replacingOccurrences(of: "end_turn", with: "max_tokens"), stop,
    ].map { "data:\($0)\n\n" }.joined()
    let http = MockTransport([{
      AIPayHTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"],
                       body: bodyStream([Data(body.utf8)]))
    }])
    let stream = try await makeClient(http).messages.stream(params())
    var events: [MessagesEvent] = []
    for try await event in stream { events.append(event) }
    XCTAssertEqual(events.count, 6)
    guard events.count == 6 else { return }
    XCTAssertEqual(events[2].delta?["partial_json"], #"{"city":"San Fr"#)
    XCTAssertEqual(events[4].delta?["stop_reason"], "max_tokens")
    XCTAssertEqual(events[4].aipay?.usageEventId, "u1")
    XCTAssertEqual(events[5].type, .messageStop)
  }

  func testMessagesReplay() async throws {
    let recovered = original.replacingOccurrences(of: #""usage_event_id":"#, with: #""replayed":true,"usage_event_id":"#)
    for raw in [receiptOnly, recovered] {
      let http = MockTransport([{ jsonResponse(200, raw) }])
      var p = params()
      p.idempotencyKey = "same"
      p.replayKey = "abcXYZ0123456789example_-replay-key"
      let stream = try await makeClient(http).messages.stream(p)
      var events: [MessagesEvent] = []
      for try await event in stream { events.append(event) }
      XCTAssertEqual(events.map(\.type), [.replay])
      XCTAssertEqual(events.first?.replay?.requestKeys, stream.requestKeys)
      XCTAssertEqual(events.first?.replay?.receiptOnly, raw == receiptOnly)
      XCTAssertEqual(http.requests.first?.headers["Replay-Key"], p.replayKey)
    }
  }

  func testRejectsUnexpectedJSONForStream() async throws {
    for raw in [original, receiptOnly.replacingOccurrences(of: "vendor/model", with: "wrong"),
                receiptOnly.replacingOccurrences(of: #""request_id":"r""#, with: #""request_id":"""#)] {
      let http = MockTransport([{ jsonResponse(200, raw) }])
      let failure = await thrownError { try await makeClient(http).messages.stream(params()) }
      let err = try XCTUnwrap(failure)
      XCTAssertEqual(requestKeysOf(err)?.sentOutputLimits?.maxTokens, 1024)
    }
  }

  func testMessagesIncompleteAndError() async throws {
    for input in [[start, stop], [start, delta], [start, change], [start, openBlock, delta, stop],
                  [start, delta, delta, stop], [start, "[DONE]"], [start, #"{"type":"error","error":{"code":"provider_error"}}"#]] {
      let http = MockTransport([{ sseResponse([sseBody(input)]) }])
      let stream = try await makeClient(http).messages.stream(params())
      let failure = await thrownError { for try await _ in stream {} }
      let err = try XCTUnwrap(failure)
      XCTAssertTrue(err is StreamTruncatedError || err is AIPayApiError)
      XCTAssertEqual(requestKeysOf(err), stream.requestKeys)
      XCTAssertEqual(http.requests.count, 1)
    }
  }

  func testMessagesPostIsNeverRetried() async throws {
    let responses: [@Sendable () throws -> AIPayHTTPResponse] = [
      { errorResponse(429, "rate_limited") }, { jsonResponse(200, "{}") },
      { sseResponse([]) }, { throw URLError(.timedOut) },
    ]
    for respond in responses {
      let http = MockTransport([respond])
      let failure = await thrownError { try await makeClient(http).messages.create(params()) }
      let err = try XCTUnwrap(failure)
      XCTAssertEqual(http.requests.count, 1)
      XCTAssertEqual(requestKeysOf(err)?.idempotencyKey, http.requests.first?.headers["Idempotency-Key"])
    }
    var p = params()
    p.replayKey = "bad"
    let http = MockTransport([{ jsonResponse(200, "{}") }])
    _ = await thrownError { try await makeClient(http).messages.create(p) }
    XCTAssertTrue(http.requests.isEmpty)
  }
}
