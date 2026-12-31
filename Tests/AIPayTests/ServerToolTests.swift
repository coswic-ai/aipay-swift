import Foundation
import XCTest
@testable import AIPay

final class ServerToolTests: XCTestCase {
  func testAllowedTools() throws {
    let caps = try XCTUnwrap(ModelCapabilities(json: [
      "responses_api": ["allowed_tools": ["types":["function"], "modes":["auto","required"]]]
    ]))
    XCTAssertEqual(caps.responsesAllowedToolModes, ["auto", "required"])
    var body = ResponsesParams(model: "test", input: "Choose a hue")
    body.tools = [ServerTool.toolSearch(),
      ["type":"function", "name":"paint", "defer_loading":true],
      ["type":"function", "name":"mix", "defer_loading":true]]
    for required in [false, true] {
      body.toolChoice = ResponsesParams.allowedTools(["paint"], required: required)
      let mode = required ? "required" : "auto"
      let expected: JSONValue = ["type":"allowed_tools", "mode":.string(mode),
        "tools":[["type":"function","name":"paint"]]]
      for stream in [false, true] {
        let request = try XCTUnwrap(JSONValue.parse(body.body(stream: stream)))
        XCTAssertEqual(request["tool_choice"], expected)
        XCTAssertEqual(request["tools"]?.arrayValue, body.tools)
      }
    }
  }

  func testDeferredTools() throws {
    let caps = try XCTUnwrap(ModelCapabilities(json: [
      "defer_loading":true,"messages_api":["tool_search":["max_results":50]]
    ]))
    XCTAssertTrue(caps.supportsDeferLoading)
    XCTAssertEqual(caps.messagesToolSearchMaxResults, 50)
    XCTAssertNil(caps.responsesToolSearchMaxResults)
    var chat = ChatParams(model: "test", messages: [])
    var alias = ChatTool.function(name: "mix_paint")
    alias.deferLoading = true
    chat.tools = [.function(name: "find_tools", deferLoading: false),
                  .function(name: "color_chip", deferLoading: true), alias]
    let search = ServerTool.toolSearch(maxResults: 1)
    XCTAssertEqual(search, ["type":"tool_search", "parameters":["max_results":1]])
    XCTAssertEqual(ServerTool.toolSearch(), ["type":"tool_search"])
    let local = ServerTool.clientToolSearch(description: "Choose hue", parameters: ["type":"object"])
    XCTAssertEqual(local, ["type":"tool_search", "execution":"client", "description":"Choose hue",
                           "parameters":["type":"object"]])
    XCTAssertEqual(ServerTool.clientToolSearch(), ["type":"tool_search", "execution":"client"])
    var msg = MessagesParams(model: "test", messages: [], maxTokens: 512)
    msg.tools = [search, ["name":"color_chip", "input_schema":["type":"object"],
                          "defer_loading":true,"eager_input_streaming":false]]
    var resp = ResponsesParams(model: "test", input: "blue?")
    resp.tools = [search, ["name":"color_chip", "type":"function", "defer_loading":true]]
    for stream in [false, true] {
      let data = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: stream))
      let tools = try XCTUnwrap(JSONValue.parse(data)?["tools"]?.arrayValue)
      XCTAssertEqual(tools, [
        ["type":"function","function":["name":"find_tools","defer_loading":false]],
        ["type":"function","function":["name":"color_chip","defer_loading":true]],
        ["type":"function","function":["name":"mix_paint"],"defer_loading":true]
      ])
      XCTAssertEqual(try JSONValue.parse(msg.body(stream: stream))?["tools"]?.arrayValue, msg.tools)
      XCTAssertEqual(try JSONValue.parse(resp.body(stream: stream))?["tools"]?.arrayValue, resp.tools)
      var delegated = resp
      delegated.tools = [local, ["name":"color_chip", "type":"function", "defer_loading":true]]
      XCTAssertEqual(try JSONValue.parse(delegated.body(stream: stream))?["tools"]?.arrayValue, delegated.tools)
    }
    let receipt = try ChatCompletion(json: ["aipay":["server_tools":[
      "tool_search":["fee_usd":"0","turns":2]
    ]]]).aipay
    XCTAssertEqual(receipt.toolSearchFeeUSD, "0")
    XCTAssertEqual(receipt.toolSearchTurns, 2)
    XCTAssertNil(receipt.toolCallsExecuted)
    XCTAssertNil(DeferredToolsDetails(["turns":2,"prompt_tokens":9,"completion_tokens":3,"total_tokens":3]))
  }

  func testAllThreeRequests() throws {
    let tools: [ServerTool] = [
      .datetime(timezone: "Asia/Taipei"),
      .webFetch(maxUses: 2, maxContentTokens: 3000, allowedDomains: ["example.com"])
    ]
    let expected: JSONValue = [
      ["type":"datetime", "timezone":"Asia/Taipei"],
      ["type":"web_fetch","max_uses":2,"max_content_tokens":3000,"allowed_domains":["example.com"]]
    ]
    var chat = ChatParams(model: "test", messages: [])
    chat.serverTools = tools
    var messages = MessagesParams(model: "test", messages: [], maxTokens: 10)
    messages.tools = tools.map(\.value)
    var responses = ResponsesParams(model: "test", input: "Now?")
    responses.tools = tools.map(\.value)
    for stream in [true, false] {
      let data = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: stream))
      for body in [data, try messages.body(stream: stream), try responses.body(stream: stream)] {
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: body)["tools"], expected)
      }
    }
    chat.webSearch = WebSearchOptions(maxUses: 1)
    chat.tools = [.function(name: "lookup")]
    let data = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: false))
    let combined = try JSONDecoder().decode(JSONValue.self, from: data)
    XCTAssertEqual(combined["tools"]?.arrayValue?.compactMap { $0["type"]?.stringValue },
                   ["function","web_search","datetime","web_fetch"])
    for version in ServerTool.WebFetchVersion.allCases {
      let value = ServerTool.webFetch(blockedDomains: ["example.com"], version: version).value
      XCTAssertEqual(value["type"]?.stringValue, version.rawValue)
      XCTAssertEqual(value["blocked_domains"], ["example.com"])
    }
    XCTAssertEqual(ServerTool.datetime().value, ["type":"datetime"])
  }

  func testStopListInChatMessagesAndResponses() throws {
    let stop: [ServerToolStop] = [
      .stepCountIs(2), .maxCost(0.025), .maxTokensUsed(1000), .finishReasonIs("stop")
    ]
    let expected: JSONValue = [
      ["type": "step_count_is", "step_count": 2],
      ["type": "max_cost", "max_cost_in_dollars": 0.025],
      ["type": "max_tokens_used", "max_tokens": 1000],
      ["type": "finish_reason_is", "reason": "stop"]
    ]
    var chat = ChatParams(model: "test", messages: [])
    let plain = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: false))
    XCTAssertNil(try JSONDecoder().decode(JSONValue.self, from: plain)["stop_server_tools_when"])
    chat.webSearch = WebSearchOptions(maxUses: 3, allowUncappedNative: false)
    chat.maxToolCalls = 1
    chat.stopServerToolsWhen = stop
    var messages = MessagesParams(model: "test", messages: [], maxTokens: 10)
    messages.tools = [ServerTool.datetime().value]
    messages.stopServerToolsWhen = stop
    var responses = ResponsesParams(model: "test", input: "Now?")
    responses.tools = messages.tools
    responses.maxToolCalls = 1
    responses.stopServerToolsWhen = ServerToolStop.list(stop)
    for stream in [true, false] {
      let data = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: stream))
      let c = try JSONDecoder().decode(JSONValue.self, from: data)
      let m = try JSONDecoder().decode(JSONValue.self, from: messages.body(stream: stream))
      let r = try JSONDecoder().decode(JSONValue.self, from: responses.body(stream: stream))
      for body in [c, m, r] { XCTAssertEqual(body["stop_server_tools_when"], expected) }
      XCTAssertEqual(c["max_tool_calls"], 1)
      XCTAssertEqual(r["max_tool_calls"], 1)
      XCTAssertNil(m["max_tool_calls"])
      XCTAssertEqual(c["tools"]?.arrayValue?.first?["parameters"]?["allow_uncapped_native"], false)
    }
    let caps = try XCTUnwrap(ModelCapabilities(json: ["server_tool_stop_conditions":["max_cost"]]))
    XCTAssertEqual(caps.serverToolStopConditions, ["max_cost"])
  }

  func testOffersAndMissingCounts() throws {
    let caps = try XCTUnwrap(ModelCapabilities(json: [
      "messages_api":["web_fetch":["types":["web_fetch"]]],
      "server_tools":["datetime":["fee_usd":"0"],"web_fetch":["max_uses":3,"max_content_tokens":100000]]
    ]))
    XCTAssertTrue(caps.supportsWebFetch && caps.supportsDatetime)
    XCTAssertEqual(caps.messagesWebFetchTypes, ["web_fetch"])
    XCTAssertEqual(caps.webFetchMaxUses, 3)
    XCTAssertEqual(caps.webFetchMaxContentTokens, 100000)
    let receipt = try ChatCompletion(json: ["aipay":["server_tools":[
      "tool_calls_executed":1, "datetime":["fee_usd":"0"],"web_fetch":["fee_usd":"0","calls":0]
    ]]]).aipay
    XCTAssertNil(receipt.datetimeCalls)
    XCTAssertEqual(receipt.toolCallsExecuted, 1)
    XCTAssertEqual(receipt.webFetchCalls, 0)
    XCTAssertEqual(receipt.webFetchFeeUSD, "0")
    XCTAssertEqual(receipt.datetimeFeeUSD, "0")
  }
}
