import Foundation
import XCTest

@testable import AIPay

private let original = #"{"id":"resp_1","model":"vendor/model","object":"response","store":false,"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"甲"}]}],"aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r"},"usage":{"input_tokens":11,"output_tokens":2,"total_tokens":13}}"#
private let receiptOnly = #"{"type":"aipay_receipt","model":"vendor/model","id":"resp_1","aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r","replayed":true,"note":"receipt only"}}"#
private let created = #"{"type":"response.created","sequence_number":0,"response":{"id":"resp_1","model":"vendor/model","object":"response","store":false,"status":"in_progress"}}"#
private let future = #"{"type":"response.future_event","sequence_number":1}"#
private let delta = #"{"type":"response.output_text.delta","sequence_number":2,"delta":"甲"}"#
private let complete = #"{"type":"response.completed","sequence_number":3,"response":{"id":"resp_1","model":"vendor/model","object":"response","store":false,"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"甲"}]}],"aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r"},"usage":{"input_tokens":11,"output_tokens":2,"total_tokens":13}}}"#
private let partial = #"{"type":"response.incomplete","sequence_number":3,"response":{"id":"resp_1","model":"vendor/model","object":"response","store":false,"status":"incomplete","output":[{"type":"message","content":[{"type":"output_text","text":"甲"}]}],"aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r"},"usage":{"input_tokens":11,"output_tokens":2,"total_tokens":13},"incomplete_details":{"reason":"max_output_tokens"}}}"#
private let mismatch = #"{"type":"response.completed","sequence_number":3,"response":{"id":"resp_2","model":"vendor/model","object":"response","store":false,"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"甲"}]}],"aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r"},"usage":{"input_tokens":11,"output_tokens":2,"total_tokens":13}}}"#
private let badUsage = #"{"type":"response.completed","sequence_number":3,"response":{"id":"resp_1","model":"vendor/model","object":"response","store":false,"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"甲"}]}],"aipay":{"usage_event_id":"u1","cost_uusd":"17","currency":"USD","request_id":"r"},"usage":{"input_tokens":11,"output_tokens":2,"total_tokens":9}}}"#
private let failed = #"{"type":"response.failed","sequence_number":3}"#
private let expectedBody = #"{"model":"vendor/model","input":"問題","instructions":"Brief","max_output_tokens":256,"stream":false,"store":false,"background":false,"previous_response_id":null,"temperature":0.0,"top_p":0.5,"top_k":0,"frequency_penalty":0.0,"presence_penalty":0.25,"stop":["END"],"tools":[{"type":"function","name":"weather"}],"tool_choice":{"type":"function","name":"weather"},"parallel_tool_calls":false,"text":{"format":{"type":"text"}},"metadata":{"project":"test"},"service_tier":"default","truncation":"disabled","reasoning":{"effort":"low"},"modalities":["text"],"include":["message.output_text.logprobs"],"top_logprobs":1,"max_tool_calls":1,"cache_control":{"type":"ephemeral"},"provider":{"zdr":true,"data_collection":"deny"},"user":"sample","prompt_cache_key":"sample","prompt_cache_retention":"24h","prompt_cache_options":{},"safety_identifier":"sample","session_id":"sample","trace":{"trace_id":"local"},"stream_options":{"include_obfuscation":false},"access_programs":null,"context_management":null,"conversation":null,"debug":null,"deferred_tools":null,"image_config":null,"models":null,"plugins":null,"prompt":null,"route":null,"stop_server_tools_when":null}"#

private func params() -> ResponsesParams {
  var p = ResponsesParams(model: "vendor/model", input: "問題", maxOutputTokens: 256)
  p.instructions = "Brief"
  p.store = false
  p.background = false
  p.previousResponseId = .null
  p.temperature = 0.0
  p.topP = 0.5
  p.topK = 0
  p.frequencyPenalty = 0.0
  p.presencePenalty = 0.25
  p.stop = ["END"]
  p.tools = [["type": "function", "name": "weather"]]
  p.toolChoice = ["type": "function", "name": "weather"]
  p.parallelToolCalls = false
  p.text = ["format": ["type": "text"]]
  p.metadata = ["project": "test"]
  p.serviceTier = "default"
  p.truncation = "disabled"
  p.reasoning = ["effort": "low"]
  p.modalities = ["text"]
  p.include = ["message.output_text.logprobs"]
  p.topLogprobs = 1
  p.maxToolCalls = 1
  p.cacheControl = ["type": "ephemeral"]
  p.user = "sample"
  p.promptCacheKey = "sample"
  p.promptCacheRetention = "24h"
  p.promptCacheOptions = [:]
  p.safetyIdentifier = "sample"
  p.sessionId = "sample"
  p.trace = ["trace_id": "local"]
  p.streamOptions = ["include_obfuscation": false]
  p.accessPrograms = .null
  p.contextManagement = .null
  p.conversation = .null
  p.debug = .null
  p.deferredTools = .null
  p.imageConfig = .null
  p.models = .null
  p.plugins = .null
  p.prompt = .null
  p.route = .null
  p.stopServerToolsWhen = .null
  p.provider = .zeroDataRetentionAndDenyCollection
  return p
}

private func events(_ frames: [String]) -> MockTransport {
  let body = frames.map { "event: item\r\ndata: \($0)\r\n\r\n" }.joined()
  return MockTransport([{
    AIPayHTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"],
                     body: bodyStream(body.utf8.map { Data([$0]) }))
  }])
}

final class ResponsesTests: XCTestCase {
  func testOrderedResponsesArePinnedToTheFirstFrame() async throws {
    let http = events([created, future, delta, complete, "[DONE]"])
    var p = ResponsesParams(models: ["first", "vendor/model"], input: "hi")
    p.route = "fallback"
    let stream = try await makeClient(http).responses.stream(p)
    var answer: ResponsesEvent?
    for try await value in stream { answer = value }
    XCTAssertEqual(answer?.response?.model, "vendor/model")
    let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
    XCTAssertNil(body["model"])
    XCTAssertEqual(body["models"], ["first", "vendor/model"])
    XCTAssertEqual(body["route"], "fallback")
    let bad = complete.replacingOccurrences(of: "vendor/model", with: "first")
    let invalid = try await makeClient(events([created, future, delta, bad, "[DONE]"])).responses.stream(p)
    do {
      for try await _ in invalid {}
      XCTFail("changed model")
    } catch is StreamTruncatedError {}
  }

  func testTeeKeepsRetentionAndOnlyAcceptsVariantReceipt() async throws {
    let variant = "vendor/model:tee"
    var request = params()
    request.provider = .zeroDataRetentionAndDenyCollection
    request.tee = true
    for id in ["vendor/model", variant] {
      request.model = id
      let http = MockTransport([{ jsonResponse(200, original.replacingOccurrences(of: "vendor/model", with: variant)) }])
      let value = try await makeClient(http).responses.create(request)
      XCTAssertEqual(value.model, variant)
      let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
      XCTAssertEqual(body["model"]?.stringValue, id)
      XCTAssertEqual(body["provider"], ["tee":true, "zdr":true, "data_collection":"deny"])
    }
    request.model = "vendor/model"
    let http = MockTransport([{ jsonResponse(200, original) }])
    do {
      _ = try await makeClient(http).responses.create(request)
      XCTFail("Unexpected ordinary receipt for a TEE request")
    } catch {
      XCTAssertEqual(http.requests.count, 1)
    }
    XCTAssertEqual(inferenceModel(variant + ":online", tee: true, chat: true), variant)
  }

  func testInputVideo() async throws {
    let http = MockTransport([{ jsonResponse(200, original) }])
    let part = ResponsesParams.inputVideo(
      url: "https://youtu.be/A23456789_B", startOffset: "2.25s", endOffset: "7.25s", fps: 1.5, processing: "static")
    let input: JSONValue = [["role": "user", "content": [part]]]
    let p = ResponsesParams(model: "vendor/model", input: input, maxOutputTokens: 128)
    _ = try await makeClient(http, options: .init()).responses.create(p)
    let body = try XCTUnwrap(JSONValue.parse(try XCTUnwrap(http.requests.first?.body)))
    XCTAssertEqual(body["input"], input)
    XCTAssertEqual(part, ["type": "input_video", "video_url": "https://youtu.be/A23456789_B", "start_offset":"2.25s","end_offset":"7.25s","fps":1.5,"processing":"static"])
    XCTAssertEqual(ResponsesParams.inputVideo(url: "u"), ["type": "input_video", "video_url": "u"])
  }

  func testWire() async throws {
    let http = MockTransport([{ jsonResponse(200, original) }])
    let value = try await makeClient(http, options: .init(autoReplayKey: true)).responses.create(params())
    let req = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(req.url.path, "/v1/responses")
    XCTAssertEqual(req.method, "POST")
    XCTAssertNil(req.headers["Anthropic-Version"])
    XCTAssertEqual(req.headers["Authorization"], "Bearer token-abc")
    XCTAssertEqual(req.headers["Idempotency-Key"], value.requestKeys.idempotencyKey)
    XCTAssertNotNil(value.requestKeys.replayKey)
    XCTAssertEqual(req.headers["Replay-Key"], value.requestKeys.replayKey)
    XCTAssertEqual(value.requestKeys.sentOutputLimits?.maxOutputTokens, 256)
    XCTAssertNil(value.requestKeys.sentOutputLimits?.maxTokens)
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(req.body)), JSONValue.parse(Data(expectedBody.utf8)))
    XCTAssertEqual(value.usage?.totalTokens, 13)
    XCTAssertEqual(value.aipay.costUUsd, "17")
    XCTAssertEqual(value.output?.first?["type"], "message")
    XCTAssertEqual(http.requests.count, 1)
  }

  func testStream() async throws {
    for end in [complete, partial] {
      let http = events([created, future, delta, end, "[DONE]"])
      let stream = try await makeClient(http).responses.stream(params())
      var frames: [ResponsesEvent] = []
      for try await event in stream { frames.append(event) }
      let final = end == complete ? "completed" : "incomplete"
      XCTAssertEqual(frames.map(\.type), [
        "response.created", "response.future_event", "response.output_text.delta", "response." + final,
      ])
      XCTAssertEqual(frames[2].delta, "甲")
      XCTAssertEqual(frames.last?.response?.status, final)
      XCTAssertEqual(frames.last?.aipay?.costUUsd, "17")
      XCTAssertEqual(frames.last?.response?.requestKeys, stream.requestKeys)
      XCTAssertEqual(http.requests.count, 1)
    }
  }

  func testReplay() async throws {
    let http = MockTransport([{ jsonResponse(200, receiptOnly) }])
    let stream = try await makeClient(http).responses.stream(params())
    var frames: [ResponsesEvent] = []
    for try await event in stream { frames.append(event) }
    XCTAssertEqual(frames.map(\.type), ["replay"])
    XCTAssertEqual(frames.first?.response?.receiptOnly, true)
    XCTAssertNil(frames.first?.response?.output)
    XCTAssertEqual(frames.first?.aipay?.replayed, true)
  }

  func testNoReceiptOnBrokenStream() async throws {
    for tail in [[], ["[DONE]"], [complete], [complete, complete, "[DONE]"], [mismatch, "[DONE]"],
                 [badUsage, "[DONE]"], [failed], [created], [delta]] {
      let http = events([created, future, delta] + tail)
      let stream = try await makeClient(http).responses.stream(params())
      do {
        for try await event in stream { XCTAssertNil(event.aipay) }
        XCTFail("expected error")
      } catch {
        XCTAssertEqual(requestKeysOf(error), stream.requestKeys)
        XCTAssertTrue(error is StreamTruncatedError || error is AIPayApiError)
      }
      XCTAssertEqual(http.requests.count, 1)
    }
  }

  func testNoRetry() async throws {
    let http = MockTransport([{ jsonResponse(503, "{}") }])
    do {
      _ = try await makeClient(http).responses.create(params())
      XCTFail("expected error")
    } catch {
      XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, http.requests.first?.headers["Idempotency-Key"])
      XCTAssertEqual(requestKeysOf(error)?.sentOutputLimits?.maxOutputTokens, 256)
    }
    XCTAssertEqual(http.requests.count, 1)
  }
}
