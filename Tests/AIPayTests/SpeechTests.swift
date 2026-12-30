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
  func testTimedAndEventSpeech() async throws {
    let marks = #"[{"text":"說","start":0,"end":0.2}]"#
    let media = "audio/pcm;rate=24000;channels=1"
    let body = #"{"words":\#(marks),"audio":"AQIDBA==","media_type":"\#(media)"}"#
    let timed = makeClient(MockTransport([
      { audio("application/json", bytes: Data(body.utf8)) },
      { jsonResponse(200, replay) },
    ]))
    var p = SpeechParams(model: "a/b", input: "說")
    p.timestampGranularities = ["word"]
    let result = try await timed.audio.speech.create(p)
    XCTAssertEqual(result.words.first?.text, "說")
    XCTAssertEqual(result.audio, Data([1,2,3,4]))
    let duplicate = try await timed.audio.speech.create(p)
    XCTAssertTrue(duplicate.receiptOnly)
    let events = [
      #"{"type":"speech.timestamps.delta","words":\#(marks),"characters":\#(marks)}"#,
      #"{"type":"speech.audio.delta","audio":"AQ=="}"#,
      #"{"type":"speech.audio.delta","audio":"AgME"}"#,
      #"{"type":"speech.audio.done","media_type":"\#(media)","usage":{"input_characters":2}}"#,
    ]
    @Sendable func response(_ parts: [String]) -> AIPayHTTPResponse {
      let bytes = Data(parts.map { "data: " + $0 + "\r\n\r\n" }.joined().utf8)
      let headers = audio("text/event-stream", change: ["X-Audio-Media-Type":media]).headers
      return AIPayHTTPResponse(status: 200, headers: headers, body: bodyStream(bytes.map { Data([$0]) }))
    }
    var live = SpeechParams(model: "a/b", input: [
      SpeechTurn(text: "Hello", voice: "A"), SpeechTurn(text: "說", instructions: "calm")
    ])
    live.streamFormat = "sse"
    live.timestampGranularities = ["word", "character"]
    actor Listener {
      var words: [SpeechTimestamp] = []
      var blocks: [Data] = []
      func append(_ chunk: SpeechChunk) { blocks.append(chunk.audio) }
      func note(_ batch: SpeechTimestamps) { words.append(contentsOf: batch.words) }
    }
    let listener = Listener()
    let http = MockTransport([{ response(events) }])
    let finished = try await makeClient(http).audio.speech.stream(live, onTimestamps: { marks in
      await listener.note(marks)
    }) { block in await listener.append(block) }
    let blocks = await listener.blocks
    let words = await listener.words
    XCTAssertEqual(blocks, [Data([1,2,3,4])])
    XCTAssertEqual(words, result.words)
    XCTAssertEqual(finished.characters, result.words)
    XCTAssertEqual(finished.bytesReceived, 4)
    let sent = try XCTUnwrap(JSONValue.parse(try XCTUnwrap(http.requests.first?.body)))
    XCTAssertEqual(sent["input"], [["text":"Hello", "voice":"A"], ["text":"說", "instructions":"calm"]])
    XCTAssertEqual(sent["timestamp_granularities"], ["word", "character"])
    for parts in [Array(events.dropLast()), [events[0], events[3]], events + events.suffix(1)] {
      let invalid = makeClient(MockTransport([{ response(Array(parts)) }]))
      do {
        _ = try await invalid.audio.speech.create(live)
        XCTFail("expected invalid or incomplete speech")
      } catch is AIPayTransportError {}
    }
  }

  func testOptionalTimingsAndInterruptedSpeech() async throws {
    let media = "audio/mpeg"
    let hello = "id: 8\nretry: 500\nother: any\nevent: start\ndata: {\"type\":\"new\"}\n\n"
    let raw = hello + "data: {\"type\":\"speech.timestamps.delta\",\"words\":[]}\n\n"
      + "data: {\"type\":\"speech.audio.delta\",\"audio\":\"\"}\n\n"
      + "data: {\"type\":\"speech.audio.delta\",\"audio\":\"AQI\"}\n\n"
    let done = "data: {\"type\":\"speech.audio.done\",\"media_type\":\"audio/mpeg\"}"
    let error = "data: {\"type\":\"error\",\"error\":{\"code\":\"speech_interrupted\"}}\n\n"
    let json = #"{"type":"speech.audio","media_type":"audio/mpeg","words":null,"url":null,"audio":"AQI"}"#
    @Sendable func stream(_ tail: String) -> AIPayHTTPResponse {
      audio("text/event-stream", change: ["X-Audio-Media-Type": media], bytes: Data((raw + tail).utf8))
    }
    let client = makeClient(MockTransport([
      { stream(done) }, { stream(done + "\n\ndata: [DONE]\n\n") }, { stream(error) },
      { audio("application/json", bytes: Data(json.utf8)) }
    ]))
    var p = SpeechParams(model: "a/b", input: "說")
    p.streamFormat = "sse"
    p.timestampGranularities = ["word", "character"]
    for _ in 0..<2 {
      let value = try await client.audio.speech.create(p)
      XCTAssertEqual(value.format, "mp3")
      XCTAssertEqual(value.audio, Data([1,2]))
      XCTAssertTrue(value.words.isEmpty && value.characters.isEmpty)
    }
    p.idempotencyKey = "keep"
    do {
      _ = try await client.audio.speech.create(p)
      XCTFail("Expected an interrupted speech error")
    } catch let failure as AIPayApiError {
      XCTAssertEqual(failure.requestKeys?.idempotencyKey, "keep")
      XCTAssertEqual(failure.code, "speech_interrupted")
      XCTAssertTrue(failure.message.contains("Idempotency-Key"))
    }
    p.idempotencyKey = nil
    p.streamFormat = "audio"
    let value = try await client.audio.speech.create(p)
    XCTAssertEqual(value.format, "mp3")
    XCTAssertEqual(value.audio, Data([1,2]))
    XCTAssertTrue(value.words.isEmpty && value.characters.isEmpty)
  }

  func testCancelledPlaybackRetainsOriginalRequestKey() async throws {
    let client = makeClient(MockTransport([{ audio() }]))
    var params = SpeechParams(model: "a/b", input: "hello", voice: "Voice", responseFormat: "pcm")
    params.idempotencyKey = "cancel-speech"
    do {
      _ = try await client.audio.speech.stream(params) { _ in throw CancellationError() }
      XCTFail("expected cancelled playback")
    } catch let error as AIPayTransportError {
      XCTAssertTrue(error.underlying is CancellationError)
      XCTAssertEqual(error.requestKeys?.idempotencyKey, "cancel-speech")
      XCTAssertNil(error.requestKeys?.replayKey)
    }
  }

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

  func testStreamDeliversAlignedPCMBeforeEOFAndReturnsOnlyTheReceiptOnReplay() async throws {
    actor Playback {
      var blocks: [Data] = []
      private var sequence = 0
      func read() -> Data? {
        XCTAssertEqual(sequence, blocks.count)
        sequence += 1
        switch sequence {
        case 1: return Data([0, 1, 255])
        case 2: return Data([10])
        default: return nil
        }
      }
      func append(_ block: SpeechChunk) {
        XCTAssertEqual(block.format, "pcm")
        XCTAssertEqual(block.sampleRateHz, 24000)
        blocks.append(block.audio)
      }
    }
    let record = Playback()
    let http = MockTransport([{
      var first = audio()
      first.body = AsyncThrowingStream(unfolding: { await record.read() })
      return first
    }, { jsonResponse(200, replay) }])
    let client = makeClient(http)
    var p = SpeechParams(model: "a/b", input: "hi")
    p.idempotencyKey = "play"
    let result = try await client.audio.speech.stream(p) { await record.append($0) }
    let blocks = await record.blocks
    XCTAssertEqual(blocks, [Data([0, 1]), Data([255, 10])])
    XCTAssertEqual(result.requestKeys.idempotencyKey, "play")
    XCTAssertEqual(result.bytesReceived, 4)
    XCTAssertEqual(result.aipay.costUUsd, "405")
    XCTAssertFalse(result.receiptOnly)
    let duplicate = try await client.audio.speech.stream(p) { _ in XCTFail("Unexpected audio") }
    XCTAssertEqual(duplicate.bytesReceived, 0)
    XCTAssertTrue(duplicate.receiptOnly)
    XCTAssertEqual(http.requests.count, 2)
  }

  func testStreamStopsOnInterruptionWithTheOriginalKey() async throws {
    for mode in ["header", "odd", "partial", "consumer"] {
      let http = MockTransport([{
        switch mode {
        case "header": return audio(change: ["X-AIPay-Cost-UUsd":"406"])
        case "odd": return audio(bytes: Data([1, 2, 3]))
        case "partial": return audio(change: ["Content-Length":"22"])
        default: return audio()
        }
      }])
      var p = SpeechParams(model: "a/b", input: "hi")
      p.idempotencyKey = "play"
      do {
        _ = try await makeClient(http).audio.speech.stream(p) { part in
          XCTAssertNotEqual(mode, "header")
          XCTAssertEqual(part.audio.count % 2, 0)
          if mode == "consumer" { throw URLError(.cannotDecodeContentData) }
        }
        XCTFail("Expected an interruption")
      } catch {
        XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "play")
      }
      XCTAssertEqual(http.requests.count, 1)
    }
  }

  func testStreamPreservesEncodedAudio() async throws {
    let client = makeClient(MockTransport([{ audio("audio/mpeg", bytes: Data([1, 2, 3])) }]))
    let result = try await client.audio.speech.stream(
      .init(model: "a/b", input: "hi", responseFormat: "mp3")
    ) { part in
      XCTAssertEqual(part.audio, Data([1, 2, 3]))
      XCTAssertNil(part.sampleRateHz)
    }
    XCTAssertEqual(result.bytesReceived, 3)
  }
}
