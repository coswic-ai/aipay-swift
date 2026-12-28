import Foundation
import XCTest

@testable import AIPay

final class ModelFallbackTests: XCTestCase {
  func testListOnlyReceiptAndLimit() async throws {
    let routed = completionJSON.replacingOccurrences(of: #""aipay":{"#, with:
      #""aipay":{"model":"fake/fake-mini","attempts":[{"model":"other","status":"skipped","reason":"model_not_allowed"},{"model":"fake/fake-mini","status":"succeeded"}],"#)
    let http = MockTransport([
      { jsonResponse(200, routed) },
      { errorResponse(422, "budget_exceeded", details: #"{"which":"per_request","max_affordable_output_tokens":3}"#) },
    ])
    var p = ChatParams(models: ["other", "fake/fake-mini"], messages: basicParams.messages, maxTokens: 32)
    p.route = "fallback"
    let sdk = makeClient(http)
    let response = try await sdk.chat.completions.create(p)
    XCTAssertEqual(response.aipay.model, "fake/fake-mini")
    XCTAssertEqual(response.aipay.attempts?.last?.status, "succeeded")
    XCTAssertEqual(response.aipay.attempts?.first?.reason, "model_not_allowed")
    let json = try XCTUnwrap(http.requests.first?.body.flatMap(JSONValue.parse))
    XCTAssertNil(json["model"])
    XCTAssertEqual(json["models"], ["other", "fake/fake-mini"])
    XCTAssertEqual(json["route"], "fallback")
    p.model = "other"
    do {
      _ = try await sdk.chat.completions.create(p)
      XCTFail("budget exceeded")
    } catch is BudgetExceededError {}
    XCTAssertEqual(http.requests.count, 2)
    XCTAssertEqual(http.requests.last?.body.flatMap(JSONValue.parse)?["model"], "other")
  }

  func testNeverSwitchAfterAChatChunk() async throws {
    let first = chunkFrame(delta: #"{"content":"hello"}"#)
    let changed = receiptFrame().replacingOccurrences(of: "fake/fake-mini", with: "other")
    let http = MockTransport([{ sseResponse([sseBody([first, changed, "[DONE]"])]) }])
    var p = basicParams
    p.models = ["other"]
    let stream = try await makeClient(http).chat.completions.stream(p)
    do {
      for try await _ in stream {}
      XCTFail("unexpected change of model")
    } catch is StreamTruncatedError {}
  }
}
