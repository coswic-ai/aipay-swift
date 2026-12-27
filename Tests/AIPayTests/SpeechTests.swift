import Foundation
import XCTest

@testable import AIPay

private let invoice = #"{"operation":"ai_audio_speech","usage_event_id":"evt","request_id":"req","cost_uusd":"405","currency":"USD","note":"測試"}"#
private let replay = #"{"model":"a/b","object":"aipay.receipt","aipay":{"operation":"ai_audio_speech","usage_event_id":"evt","request_id":"req","cost_uusd":"405","currency":"USD","replayed":true,"receipt_only":true,"note":"收據"}}"#
private let expected = #"{"model":"a/b","input":"hello","instructions":"calm","response_format":"pcm","speed":1.1,"voice":"Voice","stream_format":"audio","output_delivery":"stream","user":"u","session_id":"s","trace":{"trace_id":"trace"},"provider":{"zdr":true,"data_collection":"deny"}}"#

private func audio(
  _ type: String = "audio/pcm; rate=24000", change: [String: String] = [:],
  bytes: Data = Data([0,1,255,10])
) -> AIPayHTTPResponse {
  let encoded = Data(invoice.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  let headers = [
    "Content-Type": type, "X-AIPay-Receipt": encoded, "X-AIPay-Cost-UUsd": "405",
    "X-AIPay-Usage-Event-ID": "evt",
  ].merging(change) { _, new in new }
  return AIPayHTTPResponse(status: 200, headers: headers, body: bodyStream([bytes]))
}

final class SpeechTests: XCTestCase {
  func testFormatRates() {
    let info = SpeechInfo(raw: ["response_bytes_per_second": ["pcm": 48000, "mp3": 20098]])
    XCTAssertEqual(info.responseBytesPerSecond(for: "mp3"), 20098)
    XCTAssertNil(info.responseBytesPerSecond(for: "opus"))
  }

  func testOneDelivery() async throws {
    let http = MockTransport([{ audio() }, { jsonResponse(200, replay) }])
    let client = makeClient(http, options: .init(autoReplayKey: true))
    var p = SpeechParams(model: "a/b", input: "hello", voice: "Voice", responseFormat: "pcm")
    p.speed = 1.1
    p.instructions = "calm"
    p.provider = .zeroDataRetentionAndDenyCollection
    p.trace = ["trace_id": "trace"]
    p.user = "u"
    p.sessionId = "s"
    p.streamFormat = "audio"
    p.outputDelivery = "stream"
    p.idempotencyKey = "original"
    let r = try await client.audio.speech.create(p)
    let request = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(request.url.path, "/v1/audio/speech")
    XCTAssertEqual(request.headers["Authorization"], "Bearer token-abc")
    XCTAssertEqual(request.headers["Idempotency-Key"], "original")
    XCTAssertNil(request.headers["Replay-Key"])
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(request.body)), JSONValue.parse(Data(expected.utf8)))
    XCTAssertEqual(r.audio, Data([0,1,255,10]))
    XCTAssertEqual(r.sampleRateHz, 24000)
    XCTAssertEqual(r.aipay.costUUsd, "405")
    let duplicate = try await client.audio.speech.create(p)
    XCTAssertNil(duplicate.audio)
    XCTAssertTrue(duplicate.receiptOnly)
    XCTAssertEqual(duplicate.aipay.usageEventId, "evt")
    XCTAssertEqual(duplicate.requestKeys.idempotencyKey, "original")
    XCTAssertEqual(http.requests.count, 2)
  }

  func testOtherFormatsAndVoices() async throws {
    let info = SpeechInfo(raw: ["voices":["one"], "speed":["min":0.25, "max":2], "instructions":false])
    XCTAssertEqual(info.voices, ["one"])
    XCTAssertEqual(info.minimumSpeed, 0.25)
    XCTAssertEqual(info.instructions, false)
    for (format, type) in ["mp3":"audio/mpeg", "wav":"audio/wav", "opus":"audio/ogg", "flac":"audio/flac"] {
      let client = makeClient(MockTransport([{ audio(type) }]))
      let r = try await client.audio.speech.create(.init(model:"a/b", input:"hi", responseFormat: format))
      XCTAssertEqual(r.format, format)
      XCTAssertEqual(r.audio?.count, 4)
      XCTAssertNil(r.sampleRateHz)
    }
  }

  func testMismatches() async throws {
    for bad in [
      audio("audio/mpeg"), audio("audio/pcm"), audio(bytes: Data([0])),
      audio(change: ["X-AIPay-Receipt":"invalid="]), audio(change: ["X-AIPay-Cost-UUsd":"406"]),
      audio(change: ["X-AIPay-Usage-Event-ID":"other"]), audio(change: ["Content-Length":"33554433"]),
      jsonResponse(200, replay.replacingOccurrences(of:"a/b", with:"other")),
      jsonResponse(200, replay.replacingOccurrences(of:"true", with:"false")),
    ] {
      let http = MockTransport([{ bad }])
      var p = SpeechParams(model:"a/b", input:"hi")
      p.idempotencyKey = "original"
      do {
        _ = try await makeClient(http).audio.speech.create(p)
        XCTFail("Expected an invalid speech response")
      } catch {
        XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "original")
      }
      XCTAssertEqual(http.requests.count, 1)
    }
  }
}
