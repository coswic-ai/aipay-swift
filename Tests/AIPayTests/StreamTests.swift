import Foundation
import XCTest

@testable import AIPay

final class StreamTests: XCTestCase {
  private func stream(_ response: @escaping @Sendable () -> AIPayHTTPResponse, options: AIPayClient.Options = .init())
    async throws -> (ChatStream, MockTransport)
  {
    let transport = MockTransport([response])
    let stream = try await makeClient(transport, options: options).chat.completions.stream(basicParams)
    return (stream, transport)
  }

  func testDeltasThenReceiptThenDone() async throws {
    let (stream, transport) = try await stream {
      sseResponse([
        sseBody([
          chunkFrame(delta: #"{"role":"assistant","content":"Hel"}"#), chunkFrame(delta: #"{"content":"lo"}"#),
          receiptFrame(), "[DONE]",
        ])
      ])
    }
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["delta", "delta", "receipt"])
    var text = ""
    for event in events { if case .delta(let piece, _) = event { text += piece } }
    XCTAssertEqual(text, "Hello")
    guard case .receipt(let usage, let aipay, let finishReason) = events.last else { return XCTFail("no receipt") }
    XCTAssertEqual(usage.totalTokens, 5)
    XCTAssertEqual(aipay.costUUsd, "1234")
    XCTAssertEqual(aipay.usageEventId, "ue_1")
    XCTAssertEqual(finishReason, "stop")

    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.json?["stream"], true)
    XCTAssertEqual(stream.requestKeys.idempotencyKey, request.header("Idempotency-Key"))
  }

  func testAudioOutputInfoKeepsExactFeeAndVoiceRule() throws {
    let caps = ModelCapabilities(json: [
      "audio_output": [
        "formats": ["mp3"], "voices": .null, "stream_required": true,
        "required": true, "voice_required": false, "billing": "per_generation", "usd_per_generation": "0.03125",
      ]
    ])
    let audio: AudioOutputInfo = try XCTUnwrap(caps?.audioOutput)
    XCTAssertEqual(audio.required, true)
    XCTAssertEqual(audio.voiceRequired, false)
    XCTAssertEqual(audio.streamRequired, true)
    XCTAssertEqual(audio.billing, "per_generation")
    XCTAssertEqual(audio.usdPerGeneration, "0.03125")
    XCTAssertEqual(audio.formats, ["mp3"])
    XCTAssertNil(audio.voices)
    XCTAssertNil(ModelCapabilities(json: ["audio_output": ["voices": .null]])?.audioOutput?.voiceRequired)
    XCTAssertNil(ModelCapabilities(json: ["outputs": ["text"]])?.audioOutput)
  }

  func testLargeRequestAudioAcrossReadsWithoutVoice() async throws {
    let encoded = String(repeating: "A", count: SSEDataFrameParser.maxEventBytes + 4)
    let transport = MockTransport([{
      let frame = sseBody([
        chunkFrame(delta: #"{"audio":{"data":"\#(encoded)"}}"#), receiptFrame(), "[DONE]",
      ])
      let split = frame.index(frame.startIndex, offsetBy: 32767)
      return sseResponse([String(frame[..<split]), String(frame[split...])])
    }])
    var params = basicParams
    params.modalities = ["audio", "text"]
    let stream = try await makeClient(transport).chat.completions.stream(params)
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["audio", "receipt"])
    guard case .audio(let audio, _) = events.first else { return XCTFail("missing audio") }
    XCTAssertTrue(audio.data == encoded)
    let request = try XCTUnwrap(transport.requests.first?.json)
    XCTAssertEqual(request["modalities"], ["audio", "text"])
    XCTAssertNil(request["audio"])
    XCTAssertEqual(request["stream"], true)
  }

  func testLargeTextCannotUseTheAudioAllowance() async throws {
    let transport = MockTransport([{
      let text = String(repeating: "A", count: SSEDataFrameParser.maxEventBytes)
      return sseResponse([sseBody([chunkFrame(delta: #"{"audio":{"data":"AA=="},"content":"\#(text)"}"#)])])
    }])
    var params = basicParams
    params.modalities = ["audio", "text"]
    let stream = try await makeClient(transport).chat.completions.stream(params)
    let (events, error) = await collect(stream)
    XCTAssertTrue(events.isEmpty)
    XCTAssertTrue(error is StreamTruncatedError)
  }

  func testEveryKindOfDeltaInFrameOrder() async throws {
    let logprobs = #"{"content":[{"token":"Hi","logprob":-0.1,"bytes":[72,105],"top_logprobs":[]}],"refusal":null}"#
    let (stream, _) = try await stream {
      sseResponse([
        sseBody([
          chunkFrame(delta: #"{"role":"assistant","reasoning":"think"}"#),
          chunkFrame(delta: #"{"reasoning_details":[{"type":"reasoning.summary","summary":"s","index":0}]}"#),
          chunkFrame(delta: #"{"content":"Hi"}"#, logprobs: logprobs),
          chunkFrame(
            delta:
              #"{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"get_weather","arguments":"{\"ci"}}]}"#
          ),
          chunkFrame(delta: #"{"tool_calls":[{"index":0,"function":{"arguments":"ty\":\"Taipei\"}"}}]}"#),
          chunkFrame(delta: #"{"refusal":"no"}"#),
          chunkFrame(delta: #"{"audio":{"data":"AAA=","transcript":"hi"}}"#),
          chunkFrame(delta: #"{"content":"","reasoning":""}"#),
          receiptFrame(finishReason: #""tool_calls""#),
          "[DONE]",
        ])
      ])
    }
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(
      events.map(\.kind),
      ["reasoning", "reasoning", "delta", "logprobs", "tool_calls", "tool_calls", "refusal", "audio", "receipt"])
    guard case .reasoning(let text, let details, _) = events[0] else { return XCTFail() }
    XCTAssertEqual(text, "think")
    XCTAssertNil(details)
    guard case .reasoning(let noText, let summary, _) = events[1] else { return XCTFail() }
    XCTAssertNil(noText)
    XCTAssertEqual(summary?.first?.summary, "s")
    guard case .logprobs(let lp, _) = events[3] else { return XCTFail() }
    XCTAssertEqual(lp.content?.first?.token, "Hi")
    var arguments = ""
    for event in events {
      if case .toolCalls(let calls, _) = event { arguments += calls.compactMap(\.arguments).joined() }
    }
    XCTAssertEqual(JSONValue.parse(Data(arguments.utf8)), ["city": "Taipei"])
    guard case .toolCalls(let first, _) = events[4] else { return XCTFail() }
    XCTAssertEqual(first.first?.id, "call_1")
    XCTAssertEqual(first.first?.functionName, "get_weather")
    guard case .audio(let audio, _) = events[7] else { return XCTFail() }
    XCTAssertEqual(audio, ChatAudioDelta(data: "AAA=", transcript: "hi"))
    guard case .receipt(_, _, let finishReason) = events.last else { return XCTFail() }
    XCTAssertEqual(finishReason, "tool_calls")
  }

  func testRetainsActualLimitsAfterQuoteAndStreamLoss() async throws {
    let transport = MockTransport { _, index in
      if index == 0 {
        return errorResponse(422, "budget_exceeded",
          details: #"{"max_affordable_output_tokens":37}"#)
      }
      return sseResponse([sseBody(["[DONE]"])])
    }
    var params = basicParams
    params.maxCompletionTokens = 8000
    let response = try await makeClient(transport).chat.completions.stream(params)
    let (_, error) = await collect(response)
    let keys = try XCTUnwrap(requestKeysOf(try XCTUnwrap(error)))
    XCTAssertEqual(keys.idempotencyKey, transport.requests[1].header("Idempotency-Key"))
    XCTAssertNotEqual(keys.idempotencyKey, transport.requests[0].header("Idempotency-Key"))
    XCTAssertEqual(keys.sentOutputLimits?.maxCompletionTokens, 37)
    XCTAssertNil(keys.sentOutputLimits?.maxTokens)
    XCTAssertEqual(response.requestKeys.sentOutputLimits, keys.sentOutputLimits)
    XCTAssertEqual(transport.requests[1].json?["max_completion_tokens"]?.intValue, 37)
  }

  func testDoneWithoutReceiptIsTruncated() async throws {
    let (stream, _) = try await stream {
      sseResponse([sseBody([chunkFrame(delta: #"{"content":"partial"}"#), "[DONE]"])])
    }
    let (events, error) = await collect(stream)
    XCTAssertEqual(events.map(\.kind), ["delta"])
    let truncated = try XCTUnwrap(error as? StreamTruncatedError)
    XCTAssertEqual(truncated.requestKeys, stream.requestKeys)
    XCTAssertEqual(requestKeysOf(truncated), stream.requestKeys)
    XCTAssertEqual(truncated.requestKeys.sentOutputLimits, SentOutputLimits(maxTokens: nil, maxCompletionTokens: nil))
    XCTAssertNil(truncated.underlying)
  }

  func testEndOfBodyWithoutReceiptIsTruncated() async throws {
    let (stream, _) = try await stream { sseResponse([sseBody([chunkFrame(delta: #"{"content":"partial"}"#)])]) }
    let (_, error) = await collect(stream)
    XCTAssertTrue(error is StreamTruncatedError)
  }

  func testTransportFailureBeforeReceiptIsTruncatedWithTheCause() async throws {
    let (stream, _) = try await stream {
      sseResponse(
        [sseBody([chunkFrame(delta: #"{"content":"partial"}"#)])], failure: URLError(.networkConnectionLost))
    }
    let (events, error) = await collect(stream)
    XCTAssertEqual(events.count, 1)
    let truncated = try XCTUnwrap(error as? StreamTruncatedError)
    XCTAssertEqual((truncated.underlying as? URLError)?.code, .networkConnectionLost)
    XCTAssertEqual(truncated.requestKeys, stream.requestKeys)
  }

  func testTransportFailureAfterReceiptEndsNormally() async throws {
    let (stream, _) = try await stream {
      sseResponse([sseBody([chunkFrame(delta: #"{"content":"ok"}"#), receiptFrame()])], failure: URLError(.timedOut))
    }
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["delta", "receipt"])
  }

  func testFramesAfterTheReceiptAreIgnored() async throws {
    let (stream, _) = try await stream {
      sseResponse([sseBody([receiptFrame(), "{not json", chunkFrame(delta: #"{"content":"late"}"#), "[DONE]"])])
    }
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["receipt"])
  }

  func testErrorFrameThrowsTheTypedErrorWithKeys() async throws {
    let errorFrame =
      #"{"error":{"code":"usage_unknown","message":"settlement unknown","request_id":"req-s","details":{"outcome":"unknown","charged":false}}}"#
    let (stream, transport) = try await stream {
      sseResponse([sseBody([chunkFrame(delta: #"{"content":"Hi"}"#), errorFrame, "[DONE]"])])
    }
    let (events, error) = await collect(stream)
    XCTAssertEqual(events.map(\.kind), ["delta"])
    let providerError = try XCTUnwrap(error as? ProviderError)
    XCTAssertEqual(providerError.status, 200)
    XCTAssertTrue(providerError.outcomeUnknown)
    XCTAssertEqual(providerError.charged, false)
    XCTAssertEqual(providerError.requestId, "req-s")
    XCTAssertEqual(providerError.requestKeys, stream.requestKeys)
    XCTAssertEqual(transport.requests.count, 1, "error frames are never retried")
  }

  func testOnlyATruthyErrorMakesAnErrorFrame() async throws {
    // As the TypeScript SDK reads `error`: false, "", 0 and null are not errors; a non-empty string is.
    let falsy = ["false", #""""#, "0", "null"].map { value -> String in
      let frame = chunkFrame(delta: #"{"content":"x"}"#)
      return "{\"error\":\(value)," + frame.dropFirst()
    }
    let (stream, _) = try await stream { sseResponse([sseBody(falsy + [receiptFrame(), "[DONE]"])]) }
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["delta", "delta", "delta", "delta", "receipt"])

    let (failing, _) = try await self.stream { sseResponse([sseBody([#"{"error":"boom"}"#, "[DONE]"])]) }
    let failure = await collect(failing).1
    let thrownError = try XCTUnwrap(failure as? AIPayApiError)
    XCTAssertEqual(thrownError.code, "unknown")
    XCTAssertEqual(thrownError.requestKeys, failing.requestKeys)
  }

  func testMalformedFrameIsProtocolCorruption() async throws {
    let (stream, _) = try await stream { sseResponse([sseBody([chunkFrame(delta: #"{"content":"a"}"#), "{oops"])]) }
    let (events, error) = await collect(stream)
    XCTAssertEqual(events.count, 1)
    let truncated = try XCTUnwrap(error as? StreamTruncatedError)
    XCTAssertTrue(truncated.message.contains("malformed SSE frame"))
  }

  func testChunkBoundariesLineEndingsCommentsAndMultibyteText() async throws {
    // The same stream cut into pieces of every size, with CRLF line endings, comments, other fields and
    // a multi-byte character split across chunks.
    let text =
      ": keep-alive\r\n\r\nevent: message\r\nid: 1\r\n"
      + "data: \(chunkFrame(delta: #"{"content":"台北"}"#))\r\n\r\n"
      + ": keep-alive\n\n"
      + "data:\(chunkFrame(delta: #"{"content":" 😀"}"#))\r\r"
      + "data: \(receiptFrame())\n\n"
      + "data: [DONE]\n\n"
    let bytes = Array(text.utf8)
    for size in [1, 2, 3, 5, 7, 64, bytes.count] {
      var chunks: [Data] = []
      var index = 0
      while index < bytes.count {
        chunks.append(Data(bytes[index..<min(index + size, bytes.count)]))
        index += size
      }
      let pieces = chunks
      let transport = MockTransport([
        { AIPayHTTPResponse(status: 200, headers: ["content-type": "text/event-stream"], body: bodyStream(pieces)) }
      ])
      let stream = try await makeClient(transport).chat.completions.stream(basicParams)
      let (events, error) = await collect(stream)
      XCTAssertNil(error, "size \(size)")
      var joined = ""
      for event in events { if case .delta(let piece, _) = event { joined += piece } }
      XCTAssertEqual(joined, "台北 😀", "size \(size)")
      XCTAssertEqual(events.last?.kind, "receipt", "size \(size)")
    }
  }

  func testMultiLineDataJoinsWithNewline() throws {
    var parser = SSEDataFrameParser()
    let frames = try parser.feed(Data("data: {\"a\":\ndata: 1}\n\ndata\n\n".utf8))
    XCTAssertEqual(frames, ["{\"a\":\n1}", ""])
  }

  func testOversizedEventIsTruncated() async throws {
    let big = Data(repeating: 0x61, count: SSEDataFrameParser.maxEventBytes + 10)
    let transport = MockTransport([
      {
        AIPayHTTPResponse(
          status: 200, headers: ["content-type": "text/event-stream"],
          body: bodyStream([Data("data: ".utf8), big]))
      }
    ])
    let stream = try await makeClient(transport).chat.completions.stream(basicParams)
    let (_, error) = await collect(stream)
    let truncated = try XCTUnwrap(error as? StreamTruncatedError)
    XCTAssertTrue(truncated.underlying is SSEDataFrameParser.EventTooLarge)
  }

  func testSettledResendReturnsOneOffJSONAsAReplayEvent() async throws {
    let (stream, _) = try await stream { jsonResponse(200, completionJSON) }
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["replay"])
    guard case .replay(let completion) = events.first else { return XCTFail() }
    XCTAssertEqual(completion.aipay.costUUsd, "1234")
  }

  func testReceiptOnlyReplayPreservesChargeWithoutChoices() async throws {
    let details = """
      ,"hold_id":"sample_hold","amount_max_uusd":"7","clamped":false,
      "settlement_state":"settled","pricing_policy":"reference_markup_v1","pricing_semantics_version":3,
      "breakdown":{"provider_cost_uusd":"3","platform_fee_uusd":"0","app_margin_uusd":"0"},
      "reference_base_uusd":"3","aipay_markup_uusd":"0","model_charge_uusd":"3",
      "app_service_fee_uusd":"0","usage_tax_uusd":"0","total_charged_uusd":"3"
      """
    for fields in ["", details] {
      let body = """
        {"id":"chatcmpl_sample","object":"chat.completion","model":"sample/model","choices":[],
        "usage":{"prompt_tokens":2,"completion_tokens":1,"total_tokens":3},
        "aipay":{"usage_event_id":"sample","request_id":"sample_request","currency":"USD",
        "cost_uusd":"3","replayed":true,"note":"Receipt only."\(fields)}}
        """
      let (stream, _) = try await stream { jsonResponse(200, body) }
      let (events, error) = await collect(stream)
      XCTAssertNil(error)
      XCTAssertEqual(events.map(\.kind), ["replay"])
      guard case .replay(let completion) = events.first else { return XCTFail() }
      XCTAssertTrue(completion.choices.isEmpty)
      XCTAssertEqual(completion.aipay.replayed, true)
      XCTAssertEqual(completion.aipay.costUUsd, "3")
    }
  }

  func testErrorsBeforeTheStreamOpensAreThrownByStream() async throws {
    let transport = MockTransport([{ errorResponse(402, "insufficient_balance", details: #"{"shortfall_uusd":"5"}"#) }])
    let error = await thrownError { try await makeClient(transport).chat.completions.stream(basicParams) }
    XCTAssertEqual((error as? InsufficientBalanceError)?.shortfallUUsd, 5)
    XCTAssertNotNil((error as? AIPayApiError)?.requestKeys)
  }

  func testCancelledReaderSeesATruncatedStream() async throws {
    let (body, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
    continuation.yield(Data(sseBody([chunkFrame(delta: #"{"content":"a"}"#)]).utf8))
    let transport = MockTransport([
      { AIPayHTTPResponse(status: 200, headers: ["content-type": "text/event-stream"], body: body) }
    ])
    let stream = try await makeClient(transport).chat.completions.stream(basicParams)
    let task = Task { await collect(stream) }
    try await Task.sleep(nanoseconds: 100_000_000)
    task.cancel()
    let (events, error) = await task.value
    XCTAssertEqual(events.map(\.kind), ["delta"])
    let truncated = try XCTUnwrap(error as? StreamTruncatedError)
    XCTAssertTrue(truncated.underlying is CancellationError)
    continuation.finish()
  }
}
