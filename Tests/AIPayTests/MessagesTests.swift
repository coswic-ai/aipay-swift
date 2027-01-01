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
  func testWebPluginAndLocalHints() async throws {
    let http = MockTransport([{ jsonResponse(200, original) }])
    var p = MessagesParams(model: "vendor/model", messages: [["role": "user", "content": "look up"]], maxTokens: 128)
    p.webPlugin = WebSearchPlugin(engine: "exa", maxUses: 1, maxResults: 2, includeDomains: ["example.org"])
    p.plugins = [.responseHealing(enabled: false)]
    p.trace = ["trace_id": "local"]
    p.contextManagement = ["edits": [["type": "clear_thinking_20251015", "keep": "all"]]]
    p.user = "client"
    _ = try await makeClient(http).messages.create(p)
    let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(body["trace"], p.trace)
    XCTAssertEqual(body["context_management"], p.contextManagement)
    XCTAssertEqual(body["user"], "client")
    XCTAssertEqual(body["plugins"], [
      ["id": "web", "engine": "exa", "max_uses": 1, "max_results": 2, "include_domains": ["example.org"]],
      ["id": "response-healing", "enabled": false],
    ])
    XCTAssertNil(body["tools"])
    p.plugins = nil
    let stream = try XCTUnwrap(JSONValue.parse(try p.body(stream: true)))
    XCTAssertEqual(stream["plugins"]?.arrayValue?.count, 1)
    XCTAssertEqual(stream["trace"], p.trace)
    XCTAssertEqual(stream["context_management"], p.contextManagement)
  }

  func testContextEdits() async throws {
    let counters = #","context_management":{"applied_edits":[{"type":"clear_tool_uses_20250919","cleared_tool_uses":2,"cleared_input_tokens":60}]}}"#
    var input = params()
    input.contextManagement = [
      "edits": [
        ["type": "clear_thinking_20251015", "keep": "all"],
        ["type": "clear_tool_uses_20250919", "keep": ["type": "tool_uses", "value": 3]],
      ],
    ]
    let http = MockTransport([{ jsonResponse(200, String(original.dropLast()) + counters) }])
    let result = try await makeClient(http).messages.create(input)
    XCTAssertEqual(result.appliedEdits?.first?["cleared_tool_uses"], 2)
    XCTAssertEqual(http.requests.first?.body.flatMap(JSONValue.parse)?["context_management"], input.contextManagement)
    let payload = [start, openBlock, change, closeBlock, String(delta.dropLast()) + counters, #"{"type":"message_stop"}"#]
      .map { "data: \($0)\n\n" }.joined()
    let sse = MockTransport([{
      AIPayHTTPResponse(status: 200, headers: ["Content-Type": "text/event-stream"], body: bodyStream([Data(payload.utf8)]))
    }])
    let stream = try await makeClient(sse).messages.stream(input)
    var edits = [JSONValue]()
    for try await event in stream { edits += event.appliedEdits ?? [] }
    XCTAssertEqual(edits.count, 1)
    XCTAssertEqual(edits.first?["cleared_input_tokens"], 60)
    XCTAssertEqual(sse.requests.first?.body.flatMap(JSONValue.parse)?["context_management"], input.contextManagement)
  }

  func testInlineSystemHistory() async throws {
    let catalog = JSONValue.parse(Data(#"{"messages_api":{"context_management":{"forwarding":"provider_dependent","edits":["clear_tool_uses_20250919"]},"system_messages":{"forwarding":"provider_dependent","clear_at":["never","next_user_message"],"effort":["low","high"]}}}"#.utf8))
    let caps = try XCTUnwrap(ModelCapabilities(json: catalog))
    XCTAssertEqual(caps.messagesSystemForwarding, "provider_dependent")
    XCTAssertEqual(caps.messagesContextEdits, ["clear_tool_uses_20250919"])
    XCTAssertNil(ModelCapabilities(json: [:])?.messagesContextEdits)
    XCTAssertEqual(caps.messagesSystemClearAt, ["never", "next_user_message"])
    XCTAssertEqual(caps.messagesSystemEfforts, ["low", "high"])
    XCTAssertNil(ModelCapabilities(json: [:])?.messagesSystemEfforts)
    let http = MockTransport([{ jsonResponse(200, original) }])
    let history = try XCTUnwrap(JSONValue.parse(Data(#"[{"role":"user","content":"first"},{"role":"system","content":"trusted reminder","clear_at":"next_user_message"},{"role":"assistant","content":"ok"},{"role":"user","content":"then"},{"role":"system","content":"","output_config":{"effort":"low"}}]"#.utf8)))
    var ask = MessagesParams(model: "vendor/model", messages: try XCTUnwrap(history.arrayValue), maxTokens: 64)
    ask.outputConfig = ["effort": "high"]
    _ = try await makeClient(http).messages.create(ask)
    let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(body["messages"], history)
    XCTAssertEqual(body["output_config"], ask.outputConfig)
  }

  func testMixedCacheWrites() async throws {
    let catalog = JSONValue.parse(Data(#"{"messages_api":{"mixed_cache_control":true}}"#.utf8))
    XCTAssertTrue(try XCTUnwrap(ModelCapabilities(json: catalog)).supportsMixedMessagesCache)
    XCTAssertFalse(try XCTUnwrap(ModelCapabilities(json: [:])).supportsMixedMessagesCache)
    let writes = #"{"input_tokens":3,"output_tokens":5,"cache_creation_input_tokens":50,"cache_read_input_tokens":11,"cache_creation":{"ephemeral_5m_input_tokens":20,"ephemeral_1h_input_tokens":30}}"#
    let http = MockTransport([{ jsonResponse(200, original.replacingOccurrences(of: counts, with: writes)) }])
    var ask = MessagesParams(model: "vendor/model", messages: params().messages, maxTokens: 128)
    ask.system = [["type": "text", "text": "Policy", "cache_control": ["type": "ephemeral", "ttl": "1h"]]]
    ask.cacheControl = ["type": "ephemeral", "ttl": "5m"]
    let result = try await makeClient(http).messages.create(ask)
    let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(body["system"], ask.system)
    XCTAssertEqual(body["cache_control"], ask.cacheControl)
    XCTAssertEqual(result.usage?.cacheCreationInputTokens, 50)
    XCTAssertEqual(result.usage?.cacheCreation5mInputTokens, 20)
    XCTAssertEqual(result.usage?.cacheCreation1hInputTokens, 30)
  }

  func testReviewClientToolsAndDecline() async throws {
    let catalog = JSONValue.parse(Data(#"{"messages_api":{"client_tools":{"types":["bash","text_editor_20250124"],"bash_engines":["auto","native"]}}}"#.utf8))
    let caps = try XCTUnwrap(ModelCapabilities(json: catalog))
    XCTAssertEqual(caps.messagesClientToolTypes, ["bash", "text_editor_20250124"])
    XCTAssertEqual(caps.messagesBashEngines, ["auto", "native"])
    XCTAssertNil(ModelCapabilities(json: [:])?.messagesClientToolTypes)
    let blocks = #"[{"type":"tool_use","id":"c1","name":"bash","input":{"command":"example only"}}]"#
    let reply = #"{"type":"message","model":"vendor/model","id":"msg_1","role":"assistant","content":\#(blocks),"stop_reason":"tool_use","stop_sequence":null,"usage":\#(counts),"aipay":\#(bill)}"#
    let http = MockTransport([{ jsonResponse(200, reply) }, { jsonResponse(200, original) }])
    let api = makeClient(http).messages
    var ask = MessagesParams(model: "vendor/model", messages: params().messages, maxTokens: 128)
    ask.tools = [MessagesClientTools.bash(engine: "native"), MessagesClientTools.textEditor()]
    let answer = try await api.create(ask)
    XCTAssertEqual(http.requests.count, 1)
    let proposals = try XCTUnwrap(answer.content)
    let declined = MessagesClientTools.decline(toolUseId: try XCTUnwrap(proposals.first?["id"]?.stringValue))
    ask.messages.append(["role": "assistant", "content": .array(proposals)])
    ask.messages.append(["role": "user", "content": .array([declined])])
    _ = try await api.create(ask)
    let body = try XCTUnwrap(http.requests.last?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(body["tools"], [["type": "bash", "parameters": ["engine": "native"]],
                                   ["type": "text_editor_20250124", "name": "str_replace_editor"]])
    XCTAssertEqual(body["messages"], .array(ask.messages))
    XCTAssertEqual(declined["tool_use_id"], "c1")
    XCTAssertEqual(declined["is_error"], true)
    XCTAssertEqual(MessagesClientTools.bash(), ["type": "bash"])
    XCTAssertEqual(MessagesClientTools.bash20250124(), ["type": "bash_20250124", "name": "bash"])
  }

  func testDeferredToolUsage() async throws {
    let reply = original.replacingOccurrences(of: #""usage":{"#, with:
      #""usage":{"deferred_tools_details":{"turns":2,"prompt_tokens":43,"completion_tokens":17,"total_tokens":60},"#)
    let http = MockTransport([{ jsonResponse(200, reply) }])
    let value = try await makeClient(http, options: .init()).messages.create(params())
    XCTAssertEqual(value.usage?.cacheReadInputTokens, 11)
    let details = try XCTUnwrap(value.usage?.deferredToolsDetails)
    XCTAssertEqual(details.turns, 2)
    XCTAssertEqual(details.promptTokens, 43)
    XCTAssertEqual(details.completionTokens, 17)
    XCTAssertEqual(details.totalTokens, 60)
  }

  func testOrderedMessagesAndAnthropicFallbacks() async throws {
    let selected = start.replacingOccurrences(of: #""type":"message","usage""#, with: #""type":"message","model":"vendor/model","usage""#)
    let http = MockTransport([
      { jsonResponse(200, original) },
      { sseResponse([sseBody([selected, openBlock, change, closeBlock, delta, stop])]) },
    ])
    let client = makeClient(http)
    var m = MessagesParams(model: "first", messages: params().messages, maxTokens: 40)
    m.fallbacks = [MessagesFallback(model: "vendor/model")]
    m.route = "fallback"
    let response = try await client.messages.create(m)
    XCTAssertEqual(response.model, "vendor/model")
    let first = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(first["model"], "first")
    XCTAssertEqual(first["fallbacks"], [["model": "vendor/model"]])
    XCTAssertNil(first["models"])
    XCTAssertEqual(first["route"], "fallback")
    let next = MessagesParams(models: ["first", "vendor/model"], messages: m.messages, maxTokens: 40)
    var events: [MessagesEvent] = []
    for try await value in try await client.messages.stream(next) { events.append(value) }
    XCTAssertEqual(events.last?.type, .messageStop)
    let second = try XCTUnwrap(http.requests.last?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(second["models"], ["first", "vendor/model"])
    XCTAssertNil(second["model"])
  }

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

  func testSearchReplyCanBeSentBackWithoutQueryOrSignatureText() async throws {
    let blocks = #"[{"type":"thinking","thinking":"","signature":""},{"type":"server_tool_use","name":"web_search","id":"ws_1","input":{}},{"type":"redacted_thinking","data":"opaque"},{"type":"text","text":"Today","citations":[{"type":"web_search_result_location","url":"https://example.org","title":null,"encrypted_index":"","cited_text":""}]}]"#
    let reply = #"{"type":"message","model":"vendor/model","id":"msg_1","role":"assistant","content":\#(blocks),"stop_reason":"end_turn","stop_sequence":null,"usage":\#(counts),"aipay":\#(bill)}"#
    let http = MockTransport([{ jsonResponse(200, reply) }, { jsonResponse(200, reply) }])
    let client = makeClient(http)
    var p = MessagesParams(model: "vendor/model", messages: params().messages, maxTokens: 1024)
    p.tools = [["type": "web_search", "cache_control": ["type": "ephemeral"]]]
    let response = try await client.messages.create(p)
    p.messages += [["role": "assistant", "content": .array(try XCTUnwrap(response.content))],
                   ["role": "user", "content": "Tomorrow?"]]
    _ = try await client.messages.create(p)
    let body = try XCTUnwrap(http.requests.last?.body.flatMap(JSONValue.parse))
    XCTAssertEqual(body["messages"]?.arrayValue?[1]["content"], JSONValue.parse(Data(blocks.utf8)))
    XCTAssertEqual(body["tools"]?.arrayValue?.first?["cache_control"], ["type": "ephemeral"])
  }

  func testMessagesSearchAndCitations() async throws {
    let catalog = JSONValue.parse(Data(#"{"messages_api":{"endpoint":"/v1/messages","web_search":{"types":["web_search_20250305","web_search_20260209","web_search_20260318","web_search","openrouter:web_search"],"max_uses_limit":3,"default_max_uses":1}}}"#.utf8))
    let caps = try XCTUnwrap(ModelCapabilities(json: catalog))
    XCTAssertEqual(caps.messagesWebSearchMaxUses, 3)
    XCTAssertEqual(caps.messagesWebSearchDefaultUses, 1)
    XCTAssertNil(ModelCapabilities(json: [:])?.messagesWebSearchTypes)
    let call = #"{"type":"server_tool_use","name":"web_search","id":"a","input":{"query":"hours"}}"#
    let result = #"{"type":"web_search_tool_result","tool_use_id":"a","content":[{"type":"web_search_result","url":"https://example.org","title":"Hours","encrypted_content":"opaque"}]}"#
    let cite = #"{"type":"web_search_result_location","url":"https://example.org","title":"Hours","encrypted_index":"index","cited_text":"Today"}"#
    let usage = #"{"input_tokens":3,"output_tokens":5,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"server_tool_use":{"web_search_requests":1,"tool_calls_executed":2}}"#
    let blocks = #"[\#(call),\#(result),{"type":"text","text":"Today","citations":[\#(cite)]}]"#
    let reply = #"{"type":"message","model":"vendor/model","id":"msg_1","role":"assistant","content":\#(blocks),"stop_reason":"end_turn","stop_sequence":null,"usage":\#(usage),"aipay":\#(bill)}"#
    let events = [
      start, #"{"type":"content_block_start","index":0,"content_block":\#(call)}"#, closeBlock,
      #"{"type":"content_block_start","index":1,"content_block":\#(result)}"#,
      #"{"type":"content_block_stop","index":1}"#,
      #"{"type":"content_block_start","index":2,"content_block":{"type":"text","text":""}}"#,
      #"{"type":"content_block_delta","index":2,"delta":{"type":"text_delta","text":"Today"}}"#,
      #"{"type":"content_block_delta","index":2,"delta":{"type":"citations_delta","citation":\#(cite)}}"#,
      #"{"type":"content_block_stop","index":2}"#,
      delta.replacingOccurrences(of: counts, with: usage), stop,
    ]
    let tools: [JSONValue] = [
      MessagesWebSearch.v20250305.tool(maxUses: 5, allowedDomains: ["example.org"]),
      MessagesWebSearch.v20260209.tool(blockedDomains: ["example.org"]),
      MessagesWebSearch.v20260318.tool(userLocation: .init(city: "Taipei")),
      ["type": "web_search", "max_uses": 2],
      ["type": "openrouter:web_search", "parameters": ["engine": "exa"]],
    ]
    XCTAssertEqual(tools.compactMap { $0["type"]?.stringValue }, caps.messagesWebSearchTypes)
    XCTAssertEqual(tools[0]["name"], "web_search")
    XCTAssertEqual(tools[0]["max_uses"], 5)
    XCTAssertEqual(tools[0]["allowed_domains"], ["example.org"])
    XCTAssertEqual(tools[1]["blocked_domains"], ["example.org"])
    XCTAssertNil(tools[2]["parameters"])
    XCTAssertEqual(tools[2]["user_location"], ["type": "approximate", "city": "Taipei"])
    let history = try XCTUnwrap(JSONValue.parse(Data(blocks.utf8)))
    for tool in tools {
      let http = MockTransport([{ jsonResponse(200, reply) }])
      var p = MessagesParams(model: "vendor/model", messages: params().messages, maxTokens: 128)
      p.messages += [["role": "assistant", "content": history], ["role": "user", "content": "Again?"]]
      p.tools = [tool]
      let message = try await makeClient(http).messages.create(p)
      let body = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
      XCTAssertEqual(body["tools"], [tool])
      XCTAssertEqual(body["messages"], .array(p.messages))
      XCTAssertEqual(message.content, history.arrayValue)
      XCTAssertEqual(message.usage?.webSearchRequests, 1)
      XCTAssertEqual(message.usage?.toolCallsExecuted, 2)
    }
    let data = sseBody(events)
    let http = MockTransport([{ sseResponse([data]) }])
    var p = MessagesParams(model: "vendor/model", messages: params().messages, maxTokens: 128)
    p.tools = [tools[0]]
    var seen: [MessagesEvent] = []
    for try await value in try await makeClient(http).messages.stream(p) { seen.append(value) }
    XCTAssertEqual(seen.count, events.count)
    XCTAssertEqual(seen[3].contentBlock?["type"], "web_search_tool_result")
    XCTAssertEqual(seen[7].delta?["citation"]?["encrypted_index"], "index")
    XCTAssertEqual(seen[9].usage?.webSearchRequests, 1)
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
