import Foundation
import XCTest

@testable import AIPay

final class MediaTests: XCTestCase {
  func testAudioIsRedactedAndResponseLimitIsAccurate() async throws {
    let input = TranscriptionAudio(data: "AQI=", format: "wav")
    var output = ""
    dump(input, to: &output)
    XCTAssertFalse(output.contains(input.data))
    XCTAssertFalse(String(describing: input).contains(input.data))
    XCTAssertFalse(String(reflecting: input).contains(input.data))
    let response = jsonResponse(200, "abcdef")
    do {
      _ = try await response.collectBody(limit: 4)
      XCTFail("expected the byte limit")
    } catch let error as ResponseBodyTooLarge {
      XCTAssertEqual(error.description, "response body exceeded 4 bytes")
    }
  }

  func testChatOptionsAndAliasAfterBudgetShrink() async throws {
    let transport = MockTransport([
      { errorResponse(422, "budget_exceeded", details: #"{"max_affordable_uusd":"4500"}"#) },
      { jsonResponse(200, modelsJSON) },
      { jsonResponse(200, completionJSON) },
    ])
    var params = basicParams
    params.messages = [.user([.cached(.text("Hi"), ttl: "1h"), .cached(.text("next"))])]
    params.maxCompletionTokens = 8000
    params.reasoning = .init(effort: "low", exclude: true)
    params.reasoningEffort = "low"
    params.includeReasoning = false
    params.n = 1
    params.streamOptions = .init(includeUsage: true)
    params.usage = .init(include: false)
    _ = try await makeClient(transport).chat.completions.create(params)
    let first = try XCTUnwrap(transport.requests.first)
    let last = try XCTUnwrap(transport.requests.last)
    XCTAssertNotEqual(first.header("Idempotency-Key"), last.header("Idempotency-Key"))
    XCTAssertEqual(first.json?["max_completion_tokens"], 8000)
    XCTAssertNil(last.json?["max_tokens"])
    XCTAssertEqual(last.json?["max_completion_tokens"], 7125)
    XCTAssertEqual(last.json?["reasoning"], ["effort": "low", "exclude": true])
    XCTAssertEqual(last.json?["n"], 1)
    XCTAssertEqual(last.json?["reasoning_effort"], "low")
    XCTAssertEqual(last.json?["include_reasoning"], false)
    XCTAssertEqual(last.json?["messages"], [["role": "user", "content": [
      ["type": "text", "text": "Hi", "cache_control": ["type": "ephemeral", "ttl": "1h"]],
      ["type": "text", "text": "next", "cache_control": ["type": "ephemeral"]]
    ]]])
    XCTAssertThrowsError(try JSONEncoder().encode(ChatContentPart.cached(.cached(.text("Hi")))))
    XCTAssertEqual(last.json?["usage"], ["include": false])
    XCTAssertEqual(last.json?["stream_options"], ["include_usage": true])
  }

  func testTranscriptionAndReceiptOnlyReplay() async throws {
    let replay = receiptJSON.replacingOccurrences(of: "false", with: "true")
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"m","aipay":\#(receiptJSON),"text":"","usage":{"type":"duration","seconds":1.125}}"#) },
      { jsonResponse(200, #"{"model":"m","aipay":\#(replay)}"#) },
    ])
    let api = makeClient(transport).audio.transcriptions
    let input = TranscriptionAudio(bytes: Data([1, 2]), format: "wav")
    let call = try await api.create(model: "m", inputAudio: input, language: "zh", prompt: "嗨", responseFormat: "verbose_json")
    XCTAssertEqual(call.text, "")
    XCTAssertEqual(call.seconds, 1.125)
    XCTAssertEqual(call.aipay.costUUsd, "1234")
    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.url.path, "/v1/audio/transcriptions")
    XCTAssertEqual(request.header("Authorization"), "Bearer token-abc")
    XCTAssertNil(request.header("Replay-Key"))
    XCTAssertEqual(request.json, ["model": "m", "input_audio": ["format": "wav", "data": "AQI="],
                                  "language": "zh", "prompt": "嗨", "response_format": "verbose_json"])
    let second = try await api.create(model: "m", inputAudio: input, language: "zh", prompt: "嗨",
                                      responseFormat: "verbose_json", idempotencyKey: call.requestKeys.idempotencyKey)
    XCTAssertNil(second.text)
    XCTAssertEqual(second.aipay.replayed, true)
    XCTAssertEqual(second.requestKeys, call.requestKeys)
  }

  func testVectorAndImage() async throws {
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"e","object":"list","data":[{"object":"embedding","index":0,"embedding":[0.25,-1]}],"aipay":\#(receiptJSON)}"#) },
      { jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"AQI=","media_type":"image/png"}],"usage":{"image_count":1},"aipay":\#(receiptJSON)}"#) },
    ])
    let client = makeClient(transport)
    let vector = try await client.embeddings.create(model: "e", input: "abc", encodingFormat: "float")
    XCTAssertEqual(vector.data.first?.embedding, [0.25, -1])
    XCTAssertEqual(transport.requests.first?.url.path, "/v1/embeddings")
    XCTAssertEqual(transport.requests.first?.json, ["model": "e", "input": "abc", "encoding_format": "float"])
    XCTAssertNil(vector.requestKeys.replayKey)
    let image = try await client.images.generate(model: "i", prompt: "sky", n: 2, aspectRatio: "1:1", outputFormat: "png")
    XCTAssertEqual(image.data.first?.b64JSON, "AQI=")
    let request = try XCTUnwrap(transport.requests.last)
    XCTAssertEqual(request.url.path, "/v1/images")
    XCTAssertEqual(request.json, ["model": "i", "prompt": "sky", "n": 2, "aspect_ratio": "1:1", "output_format": "png"])
    let replay = try XCTUnwrap(image.requestKeys.replayKey)
    XCTAssertEqual(request.header("Replay-Key"), replay)
    XCTAssertFalse(String(reflecting: image.requestKeys).contains(replay))
  }

  func testNoAutomaticRetryOrLossOfKeys() async throws {
    let transport = MockTransport([
      { errorResponse(502, "usage_unknown", details: #"{"outcome":"unknown"}"#) },
      { jsonResponse(200, #"{"model":"e","object":"list","data":[],"aipay":\#(receiptJSON)}"#) },
      { jsonResponse(200, "{}") },
    ])
    let client = makeClient(transport)
    do {
      _ = try await client.audio.transcriptions.create(model: "m", inputAudio: .init(data: "AQI=", format: "mp3"), idempotencyKey: "one")
      XCTFail("expected refusal")
    } catch {
      XCTAssertTrue(error is ProviderError)
      XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "one")
    }
    do {
      _ = try await client.embeddings.create(model: "e", input: "abc", idempotencyKey: "two")
      XCTFail("expected malformed response")
    } catch {
      XCTAssertTrue(error is AIPayTransportError)
      XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "two")
    }
    do {
      _ = try await client.images.generate(model: "i", prompt: "abc")
      XCTFail("expected malformed response")
    } catch {
      XCTAssertNotNil(requestKeysOf(error)?.replayKey)
      XCTAssertEqual(requestKeysOf(error)?.replayKey, transport.requests.last?.header("Replay-Key"))
    }
    XCTAssertEqual(transport.requests.count, 3)
  }
}
