import Foundation
import XCTest
@testable import AIPay

final class ServerToolTests: XCTestCase {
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
