import Foundation
import XCTest

@testable import AIPay

final class ClientTests: XCTestCase {
  // MARK: - Request shape

  func testSendsBearerGeneratedIdempotencyKeyAndNoReplayKeyByDefault() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    let completion = try await makeClient(transport).chat.completions.create(basicParams)
    XCTAssertEqual(completion.id, "chatcmpl_1")
    XCTAssertEqual(completion.choices.first?.message.content, "hi")
    XCTAssertEqual(completion.aipay.costUUsd, "1234")
    XCTAssertEqual(completion.aipay.breakdown?.platformFeeUUsd, "134")

    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.method, "POST")
    XCTAssertEqual(request.url.absoluteString, "https://api.aipay.test/v1/chat/completions")
    XCTAssertEqual(request.header("Authorization"), "Bearer token-abc")
    XCTAssertEqual(request.header("Content-Type"), "application/json")
    let key = try XCTUnwrap(request.header("Idempotency-Key"))
    XCTAssertNotNil(UUID(uuidString: key), key)
    XCTAssertEqual(key, key.lowercased())
    XCTAssertNil(request.header("Replay-Key"), "Replay-Key is opt-in")
    XCTAssertEqual(
      request.json,
      ["model": "fake/fake-mini", "messages": [["role": "user", "content": "hello"]]])
  }

  func testDocumentedHTTPSImageAndSessionRequest() async throws {
    let catalog = modelsJSON.replacingOccurrences(
      of: #""stop_selling_at""#,
      with: #""media_input_limits":{"maximum_decoded_bytes_per_part":10485760,"maximum_body_bytes":14680064,"maximum_non_media_bytes":8388608,"content_length_required_above_bytes":327680,"maximum_url_characters":8192},"https_input":{"modalities":["image"],"maximum_url_characters":8192,"input_tokens_reserved":24000,"max_tokens_per_image":1092,"zero_data_retention":false},"stop_selling_at""#)
    let transport = MockTransport([{ jsonResponse(200, catalog) }, { jsonResponse(200, completionJSON) }])
    let client = makeClient(transport)
    let rows = try await client.models.list()
    let selected = try XCTUnwrap(rows.first { $0.httpsInput?.modalities.contains("image") == true })
    XCTAssertEqual(selected.httpsInput?.maxTokensPerImage, 1092)
    XCTAssertEqual(selected.httpsInput?.zeroDataRetention, false)
    XCTAssertNil(rows.last?.httpsInput)
    XCTAssertEqual(selected.mediaInputLimits?.maximumDecodedBytesPerPart, 10485760)
    XCTAssertEqual(selected.mediaInputLimits?.maximumBodyBytes, 14680064)
    XCTAssertEqual(selected.mediaInputLimits?.maximumNonMediaBytes, 8388608)
    XCTAssertEqual(selected.mediaInputLimits?.contentLengthRequiredAboveBytes, 327680)
    XCTAssertEqual(selected.mediaInputLimits?.maximumUrlCharacters, 8192)
    XCTAssertNil(rows.last?.mediaInputLimits)
    let model = selected.id
    let imageURL = "https://example.org/test.png"
    let threadID = "thread-7"
    let requestKey = UUID().uuidString.lowercased()
    let replayKey = generateReplayKey()
    var request = ChatParams(model: model, messages: [
      .user([.text("Describe this image."), .imageURL(imageURL)])
    ], maxTokens: 64)
    request.sessionId = threadID
    request.idempotencyKey = requestKey
    request.replayKey = replayKey
    let result = try await client.chat.completions.create(request)
    XCTAssertEqual(result.aipay.costUUsd, "1234")
    XCTAssertEqual(transport.requests.count, 2)
    let sent = try XCTUnwrap(transport.requests.last)
    XCTAssertEqual(sent.header("Idempotency-Key"), requestKey)
    XCTAssertEqual(sent.header("Replay-Key"), replayKey)
    let body = try XCTUnwrap(sent.json)
    XCTAssertEqual(body["max_tokens"], 64)
    XCTAssertEqual(body["session_id"]?.stringValue, threadID)
    let parts = try XCTUnwrap(body["messages"]?.arrayValue?.first?["content"]?.arrayValue)
    XCTAssertEqual(parts.last?["image_url"]?["url"]?.stringValue, imageURL)
  }

  func testBaseURLWithTrailingSlashOrPath() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    let client = AIPayClient(
      baseURL: URL(string: "https://api.aipay.test/")!, accessToken: "t", transport: transport)
    _ = try await client.chat.completions.create(basicParams)
    XCTAssertEqual(transport.requests.first?.url.absoluteString, "https://api.aipay.test/v1/chat/completions")
  }

  func testAutoReplayKeyGeneratesAStrongKey() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    _ = try await makeClient(transport, options: .init(autoReplayKey: true)).chat.completions.create(basicParams)
    let replayKey = try XCTUnwrap(transport.requests.first?.header("Replay-Key"))
    XCTAssertTrue((24...200).contains(replayKey.count))
    XCTAssertGreaterThanOrEqual(Set(replayKey).count, 12)
  }

  func testSuppliedKeysAreSentAsGiven() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    var params = basicParams
    params.idempotencyKey = "my-key-1"
    params.replayKey = generateReplayKey()
    _ = try await makeClient(transport).chat.completions.create(params)
    XCTAssertEqual(transport.requests.first?.header("Idempotency-Key"), "my-key-1")
    XCTAssertEqual(transport.requests.first?.header("Replay-Key"), params.replayKey)
  }

  func testChatOnlyFormatsPreserveRulesAndKeepRepliesAsText() async throws {
    let rule = "  root ::= \"是\" | \"🚀\"\n"
    let cases: [(ChatResponseFormat, JSONValue)] = [
      (.grammar(rule), ["type": "grammar", "grammar": .string(rule)]),
      (.python, ["type": "python"]),
    ]
    for (format, expected) in cases {
      let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
      var params = basicParams
      params.responseFormat = format
      _ = try await makeClient(transport).chat.completions.create(params)
      XCTAssertEqual(transport.requests.first?.json?["response_format"], expected)
    }
  }

  func testSendsEveryGivenFieldAndNothingElse() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    var params = ChatParams(
      model: "fake/fake-mini",
      messages: [
        .user("Weather in Taipei?"),
        ChatMessage(
          role: .assistant, content: .null,
          toolCalls: [.init(id: "call_1", function: .init(name: "get_weather", arguments: #"{"city":"Taipei"}"#))],
          reasoning: "Need the tool.",
          reasoningDetails: [ChatReasoningDetail(raw: ["type": "reasoning.text", "text": "Need the tool.", "index": 0])]),
        .tool(callId: "call_1", content: #"{"temp_c":24}"#),
      ],
      maxTokens: 64)
    params.logprobs = true
    params.topLogprobs = 2
    params.tools = [
      .function(
        name: "get_weather", description: "Current weather",
        parameters: ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]])
    ]
    params.toolChoice = .function(name: "get_weather")
    params.parallelToolCalls = false
    params.responseFormat = .jsonSchema(name: "w", schema: ["type": "object"], strict: true)
    params.structuredOutputs = true
    params.temperature = 0.2
    params.seed = 7
    params.stop = ["END"]
    _ = try await makeClient(transport).chat.completions.create(params)

    let body = try XCTUnwrap(transport.requests.first?.json?.objectValue)
    XCTAssertEqual(
      Set(body.keys),
      [
        "model", "messages", "max_tokens", "temperature", "seed", "stop", "response_format", "structured_outputs",
        "tools", "tool_choice", "parallel_tool_calls", "logprobs", "top_logprobs",
      ])
    XCTAssertEqual(
      body["messages"],
      [
        ["role": "user", "content": "Weather in Taipei?"],
        [
          "role": "assistant", "content": nil,
          "tool_calls": [
            ["id": "call_1", "type": "function", "function": ["name": "get_weather", "arguments": #"{"city":"Taipei"}"#]]
          ],
          "reasoning": "Need the tool.",
          "reasoning_details": [["type": "reasoning.text", "text": "Need the tool.", "index": 0]],
        ],
        ["role": "tool", "content": #"{"temp_c":24}"#, "tool_call_id": "call_1"],
      ])
    XCTAssertEqual(
      body["tools"],
      [
        [
          "type": "function",
          "function": [
            "name": "get_weather", "description": "Current weather",
            "parameters": ["type": "object", "properties": ["city": ["type": "string"]], "required": ["city"]],
          ],
        ]
      ])
    XCTAssertEqual(body["tool_choice"], ["type": "function", "function": ["name": "get_weather"]])
    XCTAssertEqual(
      body["response_format"],
      ["type": "json_schema", "json_schema": ["name": "w", "schema": ["type": "object"], "strict": true]])
    XCTAssertEqual(body["stop"], ["END"])
    XCTAssertEqual(body["temperature"], 0.2)
    XCTAssertEqual(body["seed"], 7)
    XCTAssertEqual(body["max_tokens"], 64)
    XCTAssertNil(body["stream"])
  }

  func testPreviousModelAndBothChatVideoSpellings() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    let params = ChatParams(
      model: "fake/fake-mini",
      messages: [
        .assistant("Earlier answer", model: "previous/foreign"),
        .user([
          .inputVideo(url: "https://youtu.be/A23456789_B", startOffset: "2s", endOffset: "6s", fps: 1.5, processing: "static"),
          .videoURL("https://example.org/short.mp4"),
        ]),
      ])
    _ = try await makeClient(transport).chat.completions.create(params)
    let body = try XCTUnwrap(transport.requests.first?.json)
    XCTAssertEqual(body["model"], "fake/fake-mini")
    XCTAssertEqual(body["messages"], [
      ["role": "assistant", "model": "previous/foreign", "content": "Earlier answer"],
      ["role": "user", "content": [
        ["type": "input_video", "video_url": ["url": "https://youtu.be/A23456789_B", "start_offset": "2s",
          "end_offset": "6s", "fps": 1.5, "processing": "static"]],
        ["type": "video_url", "video_url": ["url": "https://example.org/short.mp4"]],
      ]],
    ])
  }

  func testContentPartsAudioAndModalitiesWireShapes() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    var params = ChatParams(
      model: "fake/fake-mini",
      messages: [
        .user([
          .text("What is in this picture?"),
          .imageURL("data:image/png;base64,AAAA", detail: "low"),
          .imageURL("data:image/png;base64,AAAA", detail: .original),
          .inputAudio(data: "UklGRg==", format: "wav"),
          .inputAudio(data: "GkXfow==", format: "webm"),
          .videoURL("data:video/quicktime;base64,AAAAEGZ0eXBxdCAgAAAAAA=="),
          .videoURL("data:video/mp4;base64,AAAAEGZ0eXBpc29tAAAAAA=="),
          .videoClip(url: "https://youtu.be/A23456789_B", startOffset: "2.25s", endOffset: "7.25s", fps: 1.5, processing: "static"),
          .file(fileData: "data:application/pdf;base64,JVBERi0=", filename: "a.pdf"),
        ])
      ])
    params.modalities = ["text", "audio"]
    params.audio = ChatAudioOutputParams(voice: "alloy", format: "mp3")
    _ = try await makeClient(transport).chat.completions.create(params)
    let body = try XCTUnwrap(transport.requests.first?.json)
    XCTAssertEqual(
      body["messages"]?.arrayValue?.first?["content"],
      [
        ["type": "text", "text": "What is in this picture?"],
        ["type": "image_url", "image_url": ["url": "data:image/png;base64,AAAA", "detail": "low"]],
        ["type": "image_url", "image_url": ["url": "data:image/png;base64,AAAA", "detail": "original"]],
        ["type": "input_audio", "input_audio": ["data": "UklGRg==", "format": "wav"]],
        ["type": "input_audio", "input_audio": ["data": "GkXfow==", "format": "webm"]],
        ["type": "video_url", "video_url": ["url": "data:video/quicktime;base64,AAAAEGZ0eXBxdCAgAAAAAA=="]],
        ["type": "video_url", "video_url": ["url": "data:video/mp4;base64,AAAAEGZ0eXBpc29tAAAAAA=="]],
        ["type": "video_url", "video_url": ["url": "https://youtu.be/A23456789_B", "start_offset":"2.25s","end_offset":"7.25s","fps":1.5,"processing":"static"]],
        ["type": "file", "file": ["file_data": "data:application/pdf;base64,JVBERi0=", "filename": "a.pdf"]],
      ])
    XCTAssertEqual(body["modalities"], ["text", "audio"])
    XCTAssertEqual(body["audio"], ["voice": "alloy", "format": "mp3"])
  }

  func testNonStreamingReplyPassesThroughToolCallsReasoningAndLogprobs() async throws {
    let json = #"""
      {"id":"c2","object":"chat.completion","model":"fake/fake-mini","choices":[{"index":0,
       "message":{"role":"assistant","content":null,"reasoning":"think","reasoning_details":[{"type":"reasoning.summary","summary":"s"}],
         "tool_calls":[{"id":"call_1","type":"function","function":{"name":"get_weather","arguments":"{}"}}]},
       "logprobs":{"content":[{"token":"Hi","logprob":-0.1,"bytes":[72,105],"top_logprobs":[]}],"refusal":null},
       "finish_reason":"tool_calls"}],
       "usage":{"prompt_tokens":1,"completion_tokens":2,"total_tokens":3},"aipay":{"cost_uusd":"5"}}
      """#
    let transport = MockTransport([{ jsonResponse(200, json) }])
    let completion = try await makeClient(transport).chat.completions.create(basicParams)
    let choice = try XCTUnwrap(completion.choices.first)
    XCTAssertNil(choice.message.content)
    XCTAssertEqual(choice.message.reasoning, "think")
    XCTAssertEqual(choice.message.reasoningDetails?.first?.summary, "s")
    XCTAssertEqual(choice.message.toolCalls?.first?.function.name, "get_weather")
    XCTAssertEqual(choice.logprobs?.content?.first?.bytes, [72, 105])
    XCTAssertEqual(choice.finishReason, "tool_calls")
    XCTAssertEqual(completion.usage.totalTokens, 3)

    // The reply can be sent back as history.
    let history = ChatMessage.assistant(replyingWith: choice.message)
    XCTAssertEqual(history.toolCalls?.first?.id, "call_1")
    XCTAssertEqual(history.reasoning, "think")
  }

  // MARK: - Automatic retries

  func testRetryableProviderErrorIsRetriedWithTheSameKeys() async throws {
    let sleeps = SleepRecorder()
    let transport = MockTransport([
      { errorResponse(502, "provider_unavailable", details: #"{"retryable":true}"#) },
      { jsonResponse(200, completionJSON) },
    ])
    _ = try await makeClient(transport, options: .init(autoReplayKey: true), sleeps: sleeps)
      .chat.completions.create(basicParams)
    XCTAssertEqual(transport.requests.count, 2)
    XCTAssertEqual(transport.requests[0].header("Idempotency-Key"), transport.requests[1].header("Idempotency-Key"))
    XCTAssertEqual(transport.requests[0].header("Replay-Key"), transport.requests[1].header("Replay-Key"))
    XCTAssertEqual(transport.requests[0].body, transport.requests[1].body)
    XCTAssertEqual(sleeps.milliseconds, [250])
  }

  func testServiceOverloadedHonorsRetryAfter() async throws {
    let sleeps = SleepRecorder()
    let transport = MockTransport([
      { errorResponse(503, "service_overloaded", details: #"{"reason":"request_capacity","retryable":true}"#, headers: ["Retry-After": "2"]) },
      { jsonResponse(200, completionJSON) },
    ])
    var params = basicParams
    params.replayKey = generateReplayKey()
    _ = try await makeClient(transport, sleeps: sleeps).chat.completions.create(params)
    let key = try XCTUnwrap(transport.requests.first?.header("Idempotency-Key"))
    for request in transport.requests {
      XCTAssertEqual(request.header("Idempotency-Key"), key)
      XCTAssertEqual(request.header("Replay-Key"), params.replayKey)
    }
    XCTAssertEqual(transport.requests.count, 2)
    XCTAssertEqual(sleeps.milliseconds, [2000])
  }

  func testServiceUnavailableAndLedgerUnavailableAreRetried() async throws {
    for code in ["service_unavailable", "ledger_unavailable", "provider_timeout", "catalog_unavailable"] {
      let transport = MockTransport([
        { errorResponse(503, code, details: #"{"retryable":true}"#) },
        { jsonResponse(200, completionJSON) },
      ])
      _ = try await makeClient(transport).chat.completions.create(basicParams)
      XCTAssertEqual(transport.requests.count, 2, code)
    }
  }

  func testRateLimitedIsRetriedWithItsOwnBackoffAndBackoffDoubles() async throws {
    let sleeps = SleepRecorder()
    let transport = MockTransport([
      { errorResponse(429, "rate_limit_exceeded") },
      { errorResponse(429, "rate_limited") },
      { jsonResponse(200, completionJSON) },
    ])
    _ = try await makeClient(transport, sleeps: sleeps).chat.completions.create(basicParams)
    XCTAssertEqual(transport.requests.count, 3)
    XCTAssertEqual(sleeps.milliseconds, [1000, 2000])
  }

  func testRetriesStopAtMaxRetriesAndTheLastErrorKeepsTheKeys() async throws {
    let transport = MockTransport([{ errorResponse(502, "provider_unavailable", details: #"{"retryable":true}"#) }])
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    let providerError = try XCTUnwrap(error as? ProviderError)
    XCTAssertEqual(transport.requests.count, 3, "one request and two retries")
    XCTAssertEqual(providerError.requestKeys?.idempotencyKey, transport.requests[0].header("Idempotency-Key"))
    XCTAssertEqual(requestKeysOf(providerError), providerError.requestKeys)
  }

  func testMaxRetriesZeroSendsOnce() async throws {
    let transport = MockTransport([{ errorResponse(429, "rate_limit_exceeded") }])
    let error = await thrownError {
      try await makeClient(transport, options: .init(maxRetries: 0)).chat.completions.create(basicParams)
    }
    XCTAssertTrue(error is RateLimitedError)
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testNotRetriedWhenNotRetryableOrOutcomeUnknown() async throws {
    let cases: [(Int, String, String)] = [
      (502, "provider_unavailable", #"{"retryable":false,"charged":false}"#),
      (504, "provider_timeout", #"{"outcome":"unknown","retryable":false}"#),
      (502, "usage_unknown", #"{"outcome":"unknown"}"#),
      (503, "rate_limit_unavailable", "{}"),
      (503, "pricing_stale", "{}"),
      (503, "model_price_unavailable", #"{"retryable":true}"#),
      (502, "provider_error", #"{"charged_uusd":"120"}"#),
    ]
    for (status, code, details) in cases {
      let transport = MockTransport([{ errorResponse(status, code, details: details) }])
      let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
      XCTAssertEqual(transport.requests.count, 1, code)
      let apiError = try XCTUnwrap(error as? AIPayApiError, code)
      XCTAssertEqual(apiError.code, code)
      XCTAssertEqual(apiError.status, status)
      XCTAssertNotNil(apiError.requestKeys, code)
    }
  }

  func testUnknownOutcomeErrorReadsAsSuch() async throws {
    let transport = MockTransport([{ errorResponse(502, "usage_unknown", details: #"{"outcome":"unknown"}"#) }])
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    let providerError = try XCTUnwrap(error as? ProviderError)
    XCTAssertTrue(providerError.outcomeUnknown)
    XCTAssertFalse(providerError.retryable)
    XCTAssertNil(providerError.charged)
  }

  func testConnectionFailureIsRetriedWithTheSameKeysThenSurfacesWithKeys() async throws {
    let sleeps = SleepRecorder()
    let transport = MockTransport { _, _ in throw URLError(.networkConnectionLost) }
    let error = await thrownError {
      try await makeClient(transport, sleeps: sleeps).chat.completions.create(basicParams)
    }
    let transportError = try XCTUnwrap(error as? AIPayTransportError)
    XCTAssertEqual(transportError.phase, .connection)
    XCTAssertFalse(transportError.isCancellation)
    XCTAssertEqual(transport.requests.count, 3)
    XCTAssertEqual(Set(transport.requests.compactMap { $0.header("Idempotency-Key") }).count, 1)
    XCTAssertEqual(transportError.requestKeys?.idempotencyKey, transport.requests[0].header("Idempotency-Key"))
    XCTAssertEqual(sleeps.milliseconds, [250, 500])
  }

  func testCancellationIsNeverRetried() async throws {
    let transport = MockTransport { _, _ in throw URLError(.cancelled) }
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    let transportError = try XCTUnwrap(error as? AIPayTransportError)
    XCTAssertTrue(transportError.isCancellation)
    XCTAssertEqual(transport.requests.count, 1)
    XCTAssertNotNil(transportError.requestKeys)
  }

  func testCancelledDuringBackoffThrowsTheErrorThatWouldHaveBeenRetried() async throws {
    let transport = MockTransport([{ errorResponse(429, "rate_limit_exceeded") }])
    let client = AIPayClient(
      baseURL: URL(string: "https://api.aipay.test")!, tokenProvider: FakeTokens(), options: .init(),
      transport: transport,
      environment: AIPayEnvironment(sleep: { _ in throw CancellationError() }, jitterMilliseconds: { 0 }))
    let error = await thrownError { try await client.chat.completions.create(basicParams) }
    let rateLimited = try XCTUnwrap(error as? RateLimitedError)
    XCTAssertNotNil(rateLimited.requestKeys)
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testBodyFailureAfterSuccessIsNotRetried() async throws {
    let transport = MockTransport([
      {
        AIPayHTTPResponse(
          status: 200, headers: ["Content-Type": "application/json"],
          body: bodyStream([Data(#"{"id":"#.utf8)], failure: URLError(.networkConnectionLost)))
      }
    ])
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    let transportError = try XCTUnwrap(error as? AIPayTransportError)
    XCTAssertEqual(transportError.phase, .response)
    XCTAssertEqual(transportError.status, 200)
    XCTAssertNotNil(transportError.requestKeys)
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testUndecodableSuccessIsAResponseError() async throws {
    for body in ["not json", #"{"id":"x","choices":[]}"#] {
      let transport = MockTransport([{ jsonResponse(200, body) }])
      let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
      let transportError = try XCTUnwrap(error as? AIPayTransportError, body)
      XCTAssertEqual(transportError.phase, .response, body)
      XCTAssertEqual(transport.requests.count, 1)
    }
  }

  // MARK: - 401

  func testUnauthorizedRenewsOnceAndResendsTheSameKeys() async throws {
    let tokens = FakeTokens()
    let transport = MockTransport([
      { errorResponse(401, "unauthorized") },
      { jsonResponse(200, completionJSON) },
    ])
    _ = try await makeClient(transport, tokens: tokens).chat.completions.create(basicParams)
    XCTAssertEqual(tokens.refreshCount, 1)
    XCTAssertEqual(transport.requests.count, 2)
    XCTAssertEqual(transport.requests[0].header("Authorization"), "Bearer token-abc")
    XCTAssertEqual(transport.requests[1].header("Authorization"), "Bearer token-renewed-1")
    XCTAssertEqual(transport.requests[0].header("Idempotency-Key"), transport.requests[1].header("Idempotency-Key"))
  }

  func testSecondUnauthorizedIsThrown() async throws {
    let tokens = FakeTokens()
    let transport = MockTransport([{ errorResponse(401, "unauthorized") }])
    let error = await thrownError { try await makeClient(transport, tokens: tokens).chat.completions.create(basicParams) }
    XCTAssertEqual((error as? AIPayApiError)?.status, 401)
    XCTAssertEqual(tokens.refreshCount, 1)
    XCTAssertEqual(transport.requests.count, 2)
  }

  func testUnauthorizedWithAFixedTokenIsThrownAtOnce() async throws {
    let transport = MockTransport([{ errorResponse(401, "unauthorized") }])
    let client = AIPayClient(baseURL: URL(string: "https://api.aipay.test")!, accessToken: "t", transport: transport)
    let error = await thrownError { try await client.chat.completions.create(basicParams) }
    XCTAssertEqual((error as? AIPayApiError)?.status, 401)
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testRenewalFailureAfterUnauthorizedKeepsTheKeys() async throws {
    // The first attempt lost its connection (it may have run); the same-key resend got a 401 because the
    // token expired meanwhile, and renewing failed: the error must still carry the keys.
    let failures: [any Error] = [
      AIPayTransportError(phase: .connection, underlying: URLError(.notConnectedToInternet), requestKeys: nil),
      ConnectError(.signInRequired, "the session ended (the refresh token was rejected); sign in again"),
      CancellationError(),
    ]
    for failure in failures {
      let transport = MockTransport { _, index in
        if index == 0 { throw URLError(.networkConnectionLost) }
        return errorResponse(401, "unauthorized")
      }
      let error = await thrownError {
        try await makeClient(transport, tokens: FailingRenewal(failure)).chat.completions.create(basicParams)
      }
      let thrown = try XCTUnwrap(error)
      let keys = try XCTUnwrap(requestKeysOf(thrown), "\(failure)")
      XCTAssertEqual(keys.idempotencyKey, transport.requests[0].header("Idempotency-Key"))
      XCTAssertEqual(transport.requests.count, 2)
      switch failure {
      case is ConnectError: XCTAssertEqual((thrown as? ConnectError)?.kind, .signInRequired)
      case is AIPayTransportError: XCTAssertEqual((thrown as? AIPayTransportError)?.phase, .connection)
      default: XCTAssertTrue((thrown as? AIPayTransportError)?.isCancellation ?? false)
      }
    }
  }

  func testNoResendAfterCancellationDuringRenewal() async throws {
    let transport = MockTransport([{ errorResponse(401, "unauthorized") }])
    let client = makeClient(transport, tokens: CancellingRenewal())
    let result = await Task { try await client.chat.completions.create(basicParams) }.result
    XCTAssertThrowsError(try result.get()) { error in
      XCTAssertTrue((error as? AIPayTransportError)?.isCancellation ?? false)
      XCTAssertNotNil(requestKeysOf(error))
    }
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testInsecureBaseURLIsRefused() async throws {
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    for base in ["http://api.aipay.test", "ftp://api.aipay.test"] {
      let client = AIPayClient(
        baseURL: URL(string: base)!, tokenProvider: FakeTokens(), options: .init(), transport: transport,
        environment: AIPayEnvironment())
      let chat = await thrownError { try await client.chat.completions.create(basicParams) }
      XCTAssertEqual((chat as? ConnectError)?.kind, .configuration, base)
      let models = await thrownError { try await client.models.list() }
      XCTAssertEqual((models as? ConnectError)?.kind, .configuration, base)
    }
    XCTAssertEqual(transport.requests.count, 0)
    let local = AIPayClient(
      baseURL: URL(string: "http://127.0.0.1:8787")!, tokenProvider: FakeTokens(), options: .init(),
      transport: transport, environment: AIPayEnvironment())
    _ = try await local.chat.completions.create(basicParams)
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testSecretsNeverAppearInDescriptions() throws {
    let replayKey = generateReplayKey()
    var params = basicParams
    params.idempotencyKey = "idem-1"
    params.replayKey = replayKey
    let request = AIPayHTTPRequest(
      method: "POST", url: URL(string: "https://api.aipay.test/v1/chat/completions")!,
      headers: ["Authorization": "Bearer secret-access-token", "Replay-Key": replayKey], body: Data("{}".utf8))
    let connect = try AIPayConnect.createConnectURL(testConfig)
    let client = AIPayClient(baseURL: URL(string: "https://api.aipay.test")!, accessToken: "secret-access-token")
    for value in [params as Any, request as Any, connect as Any, client as Any] {
      var dumped = ""
      dump(value, to: &dumped)
      for text in [String(describing: value), String(reflecting: value), dumped] {
        XCTAssertFalse(text.contains(replayKey), text)
        XCTAssertFalse(text.contains("secret-access-token"), text)
        XCTAssertFalse(text.contains(connect.state), text)
        XCTAssertFalse(text.contains(connect.codeVerifier), text)
      }
    }
    XCTAssertTrue(String(describing: params).contains("idem-1"))
    // The transport shows nothing of the requests in flight (on Linux URLSession's own mirror would).
    XCTAssertTrue(Mirror(reflecting: URLSessionTransport()).children.isEmpty)
  }

  // MARK: - Typed errors

  func testErrorEnvelopeMapsToTypedErrors() async throws {
    let cases: [(Int, String, AIPayApiError.Type)] = [
      (402, "insufficient_balance", InsufficientBalanceError.self),
      (422, "budget_exceeded", BudgetExceededError.self),
      (403, "authorization_revoked", AuthorizationError.self),
      (403, "authorization_paused", AuthorizationError.self),
      (403, "authorization_circuit_broken", AuthorizationError.self),
      (403, "app_pricing_changed", AuthorizationError.self),
      (403, "consent_terms_changed", AuthorizationError.self),
      (403, "platform_pricing_changed", AuthorizationError.self),
      (409, "idempotency_conflict", IdempotencyConflictError.self),
      (429, "rate_limit_exceeded", RateLimitedError.self),
      (429, "rate_limited", RateLimitedError.self),
      (502, "provider_unavailable", ProviderError.self),
      (504, "provider_timeout", ProviderError.self),
      (503, "catalog_unavailable", ProviderError.self),
      (503, "service_overloaded", ProviderError.self),
      (503, "service_unavailable", ProviderError.self),
      (503, "ledger_unavailable", ProviderError.self),
      (500, "usage_unknown", ProviderError.self),
      (502, "provider_error", ProviderError.self),
      (503, "pricing_stale", AIPayApiError.self),
      (400, "invalid_request", AIPayApiError.self),
    ]
    for (status, code, type) in cases {
      let transport = MockTransport([{ errorResponse(status, code) }])
      let error = await thrownError {
        try await makeClient(transport, options: .init(maxRetries: 0, shrinkOnBudgetExceeded: false))
          .chat.completions.create(basicParams)
      }
      let apiError = try XCTUnwrap(error as? AIPayApiError, code)
      XCTAssertTrue(Swift.type(of: apiError) == type, "\(code) → \(Swift.type(of: apiError))")
      XCTAssertEqual(apiError.code, code)
      XCTAssertEqual(apiError.message, "\(code) message")
      XCTAssertEqual(apiError.requestId, "req-e")
    }
  }

  func testNonEnvelopeErrorBody() async throws {
    let transport = MockTransport([
      { AIPayHTTPResponse(status: 500, headers: [:], body: bodyStream([Data("<html>oops</html>".utf8)])) }
    ])
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    let apiError = try XCTUnwrap(error as? AIPayApiError)
    XCTAssertTrue(Swift.type(of: apiError) == AIPayApiError.self)
    XCTAssertEqual(apiError.code, "unknown")
    XCTAssertEqual(apiError.message, "HTTP 500")
    XCTAssertEqual(apiError.status, 500)
  }

  func testTypedErrorFields() async throws {
    let balance = MockTransport([{ errorResponse(402, "insufficient_balance", details: #"{"shortfall_uusd":"120000"}"#) }])
    let balanceError = await thrownError { try await makeClient(balance).chat.completions.create(basicParams) }
    XCTAssertEqual((balanceError as? InsufficientBalanceError)?.shortfallUUsd, 120_000)

    let conflict = MockTransport([{ errorResponse(409, "idempotency_conflict", details: #"{"reason":"in_flight"}"#) }])
    let conflictError = await thrownError { try await makeClient(conflict).chat.completions.create(basicParams) }
    XCTAssertEqual((conflictError as? IdempotencyConflictError)?.reason, "in_flight")

    let bare = MockTransport([{ errorResponse(409, "idempotency_conflict") }])
    let bareError = await thrownError { try await makeClient(bare).chat.completions.create(basicParams) }
    XCTAssertEqual((bareError as? IdempotencyConflictError)?.reason, "unknown")

    let provider = MockTransport([{ errorResponse(502, "provider_error", details: #"{"charged_uusd":"0"}"#) }])
    let providerError = await thrownError { try await makeClient(provider).chat.completions.create(basicParams) }
    XCTAssertEqual((providerError as? ProviderError)?.charged, false)

    let charged = MockTransport([{ errorResponse(502, "provider_error", details: #"{"charged_uusd":"120"}"#) }])
    let chargedError = await thrownError { try await makeClient(charged).chat.completions.create(basicParams) }
    XCTAssertEqual((chargedError as? ProviderError)?.charged, true)

    let snapshot = MockTransport([
      { errorResponse(409, "v5_snapshot_rejected", details: #"{"reason":"v5_snapshot_rejected","retryable":false}"#) }
    ])
    let snapshotError = await thrownError { try await makeClient(snapshot).chat.completions.create(basicParams) }
    XCTAssertEqual((snapshotError as? AIPayApiError)?.reason, "v5_snapshot_rejected")
    XCTAssertEqual((snapshotError as? AIPayApiError)?.retryable, false)
  }

  // MARK: - 422 shrink

  /// The catalog, and a chat endpoint that answers 422 with `details` until max_tokens is 7125.
  private func budgetTransport(details: String) -> MockTransport {
    MockTransport { request, _ in
      if request.url.path == "/v1/models" { return jsonResponse(200, modelsJSON) }
      if request.json?["max_tokens"]?.intValue == 7125 { return jsonResponse(200, completionJSON) }
      return errorResponse(422, "budget_exceeded", details: details)
    }
  }

  func testExtractionOptions() async throws {
    let transport = MockTransport { _, _ in jsonResponse(200, completionJSON) }
    var params = basicParams
    params.provider = ProviderOptions(
      scaledownEntities: ["code": "Inventory label", "supplier": "供應商"], dataCollection: "deny"
    )
    _ = try await makeClient(transport).chat.completions.create(params)
    let body = try XCTUnwrap(transport.requests(path: "/v1/chat/completions").first?.json)
    XCTAssertEqual(body["provider"]?["data_collection"], "deny")
    let fields = body["provider"]?["options"]?["scaledown"]?["entities"]
    XCTAssertEqual(fields?["supplier"], "供應商")
    XCTAssertEqual(fields?["code"], "Inventory label")
  }

  func testServerTokenQuoteCarriesOptionsWithoutCatalogRequest() async throws {
    let transport = MockTransport { request, _ in
      if request.json?["max_completion_tokens"]?.intValue == 37 {
        return jsonResponse(200, completionJSON)
      }
      return errorResponse(422, "budget_exceeded",
        details: #"{"max_affordable_uusd":"4500","max_affordable_output_tokens":37}"#)
    }
    var params = basicParams
    params.maxCompletionTokens = 8000
    params.provider = ProviderOptions(requireParameters: false, zdr: true, dataCollection: "deny", tee: true)
    params.verbosity = "low"
    params.user = "unit"
    params.metadata = ["sample": "one"]
    params.store = false
    params.promptCacheKey = "bucket"
    params.sessionId = "session"
    params.trace = ["example": true]
    params.safetyIdentifier = "opaque"
    params.prediction = PredictionOptions(text: "draft")
    params.serviceTier = "default"
    _ = try await makeClient(transport).chat.completions.create(params)
    let chats = transport.requests(path: "/v1/chat/completions")
    XCTAssertEqual(chats.count, 2)
    XCTAssertTrue(transport.requests(path: "/v1/models").isEmpty)
    let body = try XCTUnwrap(chats.last?.json)
    XCTAssertEqual(body["max_completion_tokens"], 37)
    XCTAssertNil(body["max_tokens"])
    XCTAssertEqual(body["provider"]?["require_parameters"], false)
    XCTAssertEqual(body["provider"]?["zdr"], true)
    XCTAssertEqual(body["provider"]?["tee"], true)
    XCTAssertEqual(body["provider"]?["data_collection"], "deny")
    XCTAssertEqual(body["verbosity"], "low")
    XCTAssertEqual(body["metadata"]?["sample"], "one")
    XCTAssertEqual(body["store"], false)
    XCTAssertEqual(body["user"], "unit")
    XCTAssertEqual(body["prompt_cache_key"], "bucket")
    XCTAssertEqual(body["session_id"], "session")
    XCTAssertEqual(body["trace"]?["example"], true)
    XCTAssertEqual(body["safety_identifier"], "opaque")
    XCTAssertEqual(body["prediction"]?["content"], "draft")
    XCTAssertEqual(body["service_tier"], "default")
    XCTAssertNotEqual(chats.first?.header("Idempotency-Key"), chats.last?.header("Idempotency-Key"))
  }

  func testAudioInputRatesAndVideoPromptLimit() async throws {
    let meta = #""audio_input_pricing":{"unit":"second","usd_per_minute":"0.006"},"video_input":{"max_prompt_tokens":200000},"prices_per_million_uusd""#
    let catalog = modelsJSON.replacingOccurrences(of: #""prices_per_million_uusd""#, with: meta)
    let client = makeClient(MockTransport { _, _ in jsonResponse(200, catalog) })
    let rows = try await client.models.list()
    let row = try XCTUnwrap(rows.first)
    XCTAssertEqual(row.audioInputPricing?.unit, "second")
    XCTAssertEqual(row.audioInputPricing?.usdPerMinute, "0.006")
    XCTAssertNil(row.audioInputPricing?.usdPerMillionTokens)
    XCTAssertEqual(row.videoMaxPromptTokens, 200000)
    let receipt = AIPayReceipt(json: [
      "audio_input_pricing": ["unit": "token", "usd_per_million_tokens": "3", "cache_usd_per_million_tokens": "0.3"],
      "audio_input_itemized": false,
    ])
    XCTAssertEqual(receipt.audioInputPricing?.usdPerMillionTokens, "3")
    XCTAssertEqual(receipt.audioInputPricing?.cacheUsdPerMillionTokens, "0.3")
    XCTAssertEqual(receipt.audioInputItemized, false)
    XCTAssertNil(AIPayReceipt(json: [:]).audioInputItemized)
  }

  func testLongDecodeReceiptAndCumulativeLimits() throws {
    let decoder = JSONDecoder()
    let raw = try decoder.decode(JSONValue.self, from: Data(#"{"long_decode":{"max_total_output_tokens":943718,"max_output_tokens_per_request":65536,"resume_input_reservation_tokens":1048576,"continuation_id":"gemini-continuation","billed_per_request":true}}"#.utf8))
    let caps = try XCTUnwrap(ModelCapabilities(json: raw))
    XCTAssertEqual(caps.maxTotalOutputTokens, 943718)
    XCTAssertEqual(caps.maxOutputTokensPerRequest, 65536)
    XCTAssertEqual(caps.resumeInputReservationTokens, 1048576)
    XCTAssertEqual(caps.continuationId, "gemini-continuation")
    XCTAssertEqual(caps.billedPerRequest, true)
    XCTAssertNil(ModelCapabilities(json: [:])?.maxTotalOutputTokens)
    let receipt = AIPayReceipt(json: ["continuation_receipt":"opaque-previous-receipt"])
    XCTAssertNil(AIPayReceipt(json: [:]).continuationReceipt)
    let proof = try XCTUnwrap(receipt.continuationReceipt)
    XCTAssertEqual(proof, "opaque-previous-receipt")
    var chat = ChatParams(model: "test/model", messages: [.user("Hi")], maxTokens: 64)
    var messages = MessagesParams(model: "test/model", messages: [["role":"user", "content":"Hi"]], maxTokens: 64)
    var responses = ResponsesParams(model: "test/model", input: "Hi", maxOutputTokens: 64)
    chat.continuationReceipt = proof
    messages.continuationReceipt = proof
    responses.continuationReceipt = proof
    for stream in [false, true] {
      let body = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: stream))
      for data in [body, try messages.body(stream: stream), try responses.body(stream: stream)] {
        let wire = try decoder.decode(JSONValue.self, from: data)
        XCTAssertEqual(wire["continuation_receipt"]?.stringValue, proof)
        XCTAssertNil(wire["continuationReceipt"])
      }
    }
  }

  func testPriorityPreferencesRatesAndMissingLabel() throws {
    let decoder = JSONDecoder()
    func json(_ source: String) throws -> JSONValue {
      try decoder.decode(JSONValue.self, from: Data(source.utf8))
    }
    // Existing initializer references stay source-compatible.
    let makeChat: (String, [ChatMessage], Int?) -> ChatParams = ChatParams.init(model:messages:maxTokens:)
    let makeMessages: (String, [JSONValue], Int) -> MessagesParams = MessagesParams.init(model:messages:maxTokens:)
    let makeResponse: (String, JSONValue, Int?) -> ResponsesParams = ResponsesParams.init(model:input:maxOutputTokens:)
    var chat = makeChat("test/model", [.user("Hi")], 16)
    var messages = makeMessages("test/model", [["role":"user", "content":"Hi"]], 16)
    var responses = makeResponse("test/model", "Hi", 16)
    let old = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: false))
    for data in [old, try messages.body(stream: false), try responses.body(stream: false)] {
      let wire = try decoder.decode(JSONValue.self, from: data)
      XCTAssertNil(wire["service_tier"])
      XCTAssertNil(wire["speed"])
    }
    chat.serviceTier = "priority"
    chat.speed = "fast"
    messages.serviceTier = "standard_only"
    let standard = try decoder.decode(JSONValue.self, from: messages.body(stream: false))
    XCTAssertEqual(standard["service_tier"]?.stringValue, "standard_only")
    XCTAssertNil(standard["speed"])
    messages.serviceTier = "fast"
    messages.speed = "fast"
    responses.serviceTier = "priority"
    responses.speed = "fast"
    for stream in [false, true] {
      let body = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: stream))
      for (index, data) in [body, try messages.body(stream: stream), try responses.body(stream: stream)].enumerated() {
        let wire = try decoder.decode(JSONValue.self, from: data)
        XCTAssertEqual(wire["service_tier"]?.stringValue, index == 1 ? "fast" : "priority")
        XCTAssertEqual(wire["speed"]?.stringValue, "fast")
      }
    }
    let offer = try XCTUnwrap(ModelInfo(json: json(#"{"id":"sample","aipay":{"priority":{"service_tier":"priority","endpoints":["/v1/messages"],"parameters":{"tools":false},"max_prompt_tokens":1000,"supports_zero_data_retention":false,"prices_per_million_uusd":{"in_tok":"500000"},"input_price_tiers":[{"after_prompt_tokens":700,"reference_prices_per_million_uusd":{"in_tok":"700000"},"retail_prices_per_million_uusd":{"in_tok":"700000"}}]}}}"#))?.priority)
    XCTAssertEqual(offer.endpoints, ["/v1/messages"])
    XCTAssertEqual(offer.maxPromptTokens, 1000)
    XCTAssertEqual(offer.parameters["tools"], false)
    XCTAssertEqual(offer.supportsZeroDataRetention, false)
    XCTAssertEqual(offer.pricesPerMillionUUsd["in_tok"], "500000")
    XCTAssertEqual(offer.inputPriceTiers.first?.retailPricesPerMillionUUsd["in_tok"], "700000")
    XCTAssertNil(ModelInfo(json: ["id":"other"])?.priority)
    let rate = try XCTUnwrap(AIPayReceipt(json: json(#"{"service_tier":{"requested":"priority","served":null,"billed":"default","basis":"matched_cost"}}"#)).serviceTier)
    XCTAssertEqual(rate.requested, "priority")
    XCTAssertNil(rate.served)
    XCTAssertEqual(rate.billed, "default")
    XCTAssertEqual(rate.basis, "matched_cost")
    XCTAssertNil(AIPayReceipt(json: [:]).serviceTier)
    let future = AIPayReceipt(json: ["service_tier":["requested":"priority", "served":"new-tier", "billed":"default", "basis":"reported"]])
    XCTAssertEqual(future.serviceTier?.served, "new-tier")
    let flex = AIPayReceipt(json: ["service_tier":["requested":"flex", "served":"default", "billed":"flex", "basis":"reported"]])
    XCTAssertEqual(flex.serviceTier?.served, "default")
    XCTAssertEqual(flex.serviceTier?.billed, "flex")
  }

  func testTextPluginWireAndReceipt() throws {
    let options: [TextPlugin] = [.contextCompression(enabled: false), .responseHealing()]
    var chat = ChatParams(model: "test/model", messages: [.user("JSON")])
    chat.textPlugins = options
    chat.fileParser = FileParserPlugin(engine: .native)
    let decoder = JSONDecoder()
    let data = try JSONEncoder().encode(ChatRequestBody(params: chat, stream: false))
    let wire = try decoder.decode(JSONValue.self, from: data)
    XCTAssertEqual(wire["plugins"]?.arrayValue?.count, 3)
    XCTAssertEqual(wire["plugins"]?.arrayValue?[1]["enabled"]?.boolValue, false)
    XCTAssertEqual(wire["plugins"]?.arrayValue?[2]["id"]?.stringValue, "response-healing")
    var responses = ResponsesParams(model: "test/model", input: "JSON")
    responses.plugins = chat.fileParser?.plugins
    responses.textPlugins = options
    let response = try decoder.decode(JSONValue.self, from: responses.body(stream: false))
    XCTAssertEqual(response["plugins"], wire["plugins"])
    var messages = MessagesParams(model: "test/model", messages: [["role": "user", "content": "JSON"]], maxTokens: 30)
    messages.plugins = [.responseHealing()]
    messages.transforms = []
    let native = try decoder.decode(JSONValue.self, from: messages.body(stream: true))
    XCTAssertEqual(native["transforms"], .array([]))
    XCTAssertEqual(native["plugins"]?.arrayValue?.first?["id"]?.stringValue, "response-healing")
    chat.textPlugins = nil
    chat.transforms = [.middleOut]
    let alias = try decoder.decode(JSONValue.self, from: JSONEncoder().encode(ChatRequestBody(params: chat, stream: false)))
    XCTAssertEqual(alias["transforms"], .array([.string("middle-out")]))
    let receipt = AIPayReceipt(json: ["response_healing": "repaired", "context_compression": ["context_tokens": 8192, "warning": "middle"]])
    let model = try XCTUnwrap(ModelInfo(json: ["id": "test", "aipay": [
      "response_healing": ["supported": true, "stream": false, "max_bytes": 1000000],
      "context_compression": ["supported": true, "context_tokens": 8192, "default_enabled": true]
    ]]))
    XCTAssertTrue(model.supportsResponseHealing)
    XCTAssertEqual(model.responseHealingMaxBytes, 1000000)
    XCTAssertTrue(model.supportsContextCompression)
    XCTAssertTrue(model.contextCompressionDefault)
    XCTAssertEqual(model.compressionContextTokens, 8192)
    XCTAssertFalse(try XCTUnwrap(ModelInfo(json: ["id": "old"])).supportsResponseHealing)
    XCTAssertTrue(receipt.responseRepaired)
    XCTAssertEqual(receipt.compressionContextTokens, 8192)
    XCTAssertEqual(receipt.compressionWarning, "middle")
  }

  func testPartialLongAnswerReceipt() {
    XCTAssertNil(AIPayReceipt(json: [:]).videoSecondsLimit)
    XCTAssertNil(AIPayReceipt(json: [:]).videoSecondsHint)
    XCTAssertEqual(AIPayReceipt(json: ["video_seconds_hint": "Lower fps."]).videoSecondsHint, "Lower fps.")
    XCTAssertEqual(AIPayReceipt(json: ["video_seconds_limit": 9]).videoSecondsLimit, 9)
    XCTAssertNil(AIPayReceipt(json: [:]).cutReason)
    XCTAssertEqual(AIPayReceipt(json: ["cut_reason": "time_limit"]).cutReason, "time_limit")
    XCTAssertEqual(AIPayReceipt(json: ["cut_reason": "output_size_limit"]).cutReason, "output_size_limit")
  }

  func testWholePromptPricesRequireServerQuote() async throws {
    let prices = #""input_price_tiers":[{"after_prompt_tokens":32000,"reference_prices_per_million_uusd":{"in_tok":"2500000","out_tok":"15000000"},"retail_prices_per_million_uusd":{"in_tok":"2800000","out_tok":"16800000"}}],"prices_per_million_uusd""#
    let catalog = modelsJSON.replacingOccurrences(of: #""prices_per_million_uusd""#, with: prices)
    let transport = MockTransport { request, _ in
      if request.url.path == "/v1/models" { return jsonResponse(200, catalog) }
      return errorResponse(422, "budget_exceeded", details: #"{"max_affordable_uusd":"4500"}"#)
    }
    let client = makeClient(transport)
    let rows = try await client.models.list()
    let band = try XCTUnwrap(rows.first?.pricing.inputPriceTiers.first)
    XCTAssertEqual(band.afterPromptTokens, 32000)
    XCTAssertEqual(band.referencePricesPerMillionUUsd["out_tok"], "15000000")
    XCTAssertEqual(band.retailPricesPerMillionUUsd["out_tok"], "16800000")
    XCTAssertEqual(AIPayReceipt(json: ["price_tier_after_prompt_tokens": 32000]).priceTierAfterPromptTokens, 32000)
    XCTAssertEqual(AIPayReceipt(json: ["price_tier_after_prompt_tokens": 0]).priceTierAfterPromptTokens, 0)
    XCTAssertNil(AIPayReceipt(json: [:]).priceTierAfterPromptTokens)
    var params = basicParams
    params.maxTokens = 8000
    let error = await thrownError { try await client.chat.completions.create(params) }
    XCTAssertTrue(error is BudgetExceededError)
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
  }

  func testFullInputReserveKeepsTheOriginalRequest() async {
    for details in [
      #"{"reason":"full_input_reserve","max_affordable_uusd":"4500"}"#,
      #"{"reason":"full_input_reserve","max_affordable_uusd":"4500","max_affordable_output_tokens":37}"#,
    ] {
      let transport = budgetTransport(details: details)
      let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
      XCTAssertEqual((error as? BudgetExceededError)?.reason, "full_input_reserve")
      XCTAssertTrue(transport.requests(path: "/v1/models").isEmpty)
      XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
    }
  }

  func testOutOfRangeTokenQuoteStopsWithoutAnEstimate() async {
    let transport = budgetTransport(details: #"{"max_affordable_output_tokens":5000000000,"max_affordable_uusd":"4500"}"#)
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    XCTAssertTrue(error is BudgetExceededError)
    XCTAssertNil((error as? BudgetExceededError)?.maxAffordableOutputTokens)
    XCTAssertTrue(transport.requests(path: "/v1/models").isEmpty)
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
  }

  func testZeroTokenQuoteStopsWithoutAnEstimate() async {
    let transport = budgetTransport(details: #"{"max_affordable_output_tokens":0,"max_affordable_uusd":"4500"}"#)
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    XCTAssertEqual((error as? BudgetExceededError)?.maxAffordableOutputTokens, 0)
    XCTAssertTrue(transport.requests(path: "/v1/models").isEmpty)
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
  }

  func testBudgetExceededShrinksMaxTokensAndRetriesOnceWithNewKeys() async throws {
    let transport = budgetTransport(
      details: #"{"which":"per_request","limit_uusd":"5000","max_affordable_uusd":"4500"}"#)
    var params = basicParams
    params.maxTokens = 8000
    params.temperature = 0.3
    let completion = try await makeClient(transport, options: .init(autoReplayKey: true))
      .chat.completions.create(params)
    XCTAssertEqual(completion.id, "chatcmpl_1")
    let chats = transport.requests(path: "/v1/chat/completions")
    XCTAssertEqual(chats.count, 2)
    // 4500 µUSD × 0.95 ÷ 0.6 µUSD per output token = 7125 (the listed price is already retail).
    XCTAssertEqual(chats[1].json?["max_tokens"], 7125)
    XCTAssertEqual(chats[1].json?["temperature"], 0.3)
    XCTAssertNotEqual(chats[0].header("Idempotency-Key"), chats[1].header("Idempotency-Key"))
    XCTAssertNotNil(chats[1].header("Replay-Key"))
    XCTAssertNotEqual(chats[0].header("Replay-Key"), chats[1].header("Replay-Key"))
    XCTAssertNil(transport.requests(path: "/v1/models").first?.header("Authorization"))
  }

  func testBudgetExceededWithoutMaxTokensUsesTheModelDefault() async throws {
    // Default 1024 output tokens; 4500 µUSD affords 7125, which is not smaller: no shrink.
    let transport = budgetTransport(details: #"{"which":"daily","max_affordable_uusd":"4500"}"#)
    let error = await thrownError { try await makeClient(transport).chat.completions.create(basicParams) }
    XCTAssertTrue(error is BudgetExceededError)
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)

    // 300 µUSD affords 475 < 1024: shrinks to 475.
    let shrinking = MockTransport { request, _ in
      if request.url.path == "/v1/models" { return jsonResponse(200, modelsJSON) }
      if request.json?["max_tokens"]?.intValue == 475 { return jsonResponse(200, completionJSON) }
      return errorResponse(422, "budget_exceeded", details: #"{"which":"daily","max_affordable_uusd":"300"}"#)
    }
    _ = try await makeClient(shrinking).chat.completions.create(basicParams)
    let chats = shrinking.requests(path: "/v1/chat/completions")
    XCTAssertEqual(chats.count, 2)
    XCTAssertNil(chats[0].json?["max_tokens"])
    XCTAssertEqual(chats[1].json?["max_tokens"], 475)
  }

  func testBudgetExceededIsThrownWhenShrinkingIsOffOrImpossible() async throws {
    let off = budgetTransport(details: #"{"which":"daily","limit_uusd":"2000000","max_affordable_uusd":"0"}"#)
    let error = await thrownError {
      try await makeClient(off, options: .init(shrinkOnBudgetExceeded: false)).chat.completions.create(basicParams)
    }
    let budget = try XCTUnwrap(error as? BudgetExceededError)
    XCTAssertEqual(budget.which, "daily")
    XCTAssertEqual(budget.limitUUsd, 2_000_000)
    XCTAssertEqual(budget.maxAffordableUUsd, 0)
    XCTAssertNotNil(budget.requestKeys)

    // Nothing affordable: thrown, no second chat request.
    let nothing = budgetTransport(details: #"{"which":"monthly","max_affordable_uusd":"0"}"#)
    let nothingError = await thrownError { try await makeClient(nothing).chat.completions.create(basicParams) }
    XCTAssertTrue(nothingError is BudgetExceededError)
    XCTAssertEqual(nothing.requests(path: "/v1/chat/completions").count, 1)

    // A second 422 after the shrink is thrown (one shrink only).
    let twice = MockTransport { request, _ in
      if request.url.path == "/v1/models" { return jsonResponse(200, modelsJSON) }
      return errorResponse(422, "budget_exceeded", details: #"{"which":"daily","max_affordable_uusd":"300"}"#)
    }
    var params = basicParams
    params.maxTokens = 2000
    let twiceError = await thrownError { try await makeClient(twice).chat.completions.create(params) }
    XCTAssertTrue(twiceError is BudgetExceededError)
    XCTAssertEqual(twice.requests(path: "/v1/chat/completions").count, 2)
  }

  func testBudgetShrinkNeedsAKnownPricingPolicy() async throws {
    let unknownPolicy = modelsJSON.replacingOccurrences(of: "reference_markup_v1", with: "future_policy_v9")
    let transport = MockTransport { request, _ in
      if request.url.path == "/v1/models" { return jsonResponse(200, unknownPolicy) }
      return errorResponse(422, "budget_exceeded", details: #"{"which":"daily","max_affordable_uusd":"300"}"#)
    }
    var params = basicParams
    params.maxTokens = 2000
    let error = await thrownError { try await makeClient(transport).chat.completions.create(params) }
    XCTAssertTrue(error is BudgetExceededError)
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
  }

  func testNoBudgetShrinkAfterCancellation() async throws {
    // The caller is cancelled after the 422 was read, while the SDK prices the smaller request: nothing more is
    // sent. (The models list is cached first, so pricing sends nothing; the clock read cancels the caller.)
    let answered = Flag()
    let clock = TestClock()
    let transport = MockTransport { request, _ in
      if request.url.path == "/v1/models" { return jsonResponse(200, modelsJSON) }
      answered.set()
      return errorResponse(422, "budget_exceeded", details: #"{"which":"daily","max_affordable_uusd":"300"}"#)
    }
    let client = AIPayClient(
      baseURL: URL(string: "https://api.aipay.test")!, tokenProvider: FakeTokens(), options: .init(), transport: transport,
      environment: AIPayEnvironment(
        now: {
          if answered.isSet { withUnsafeCurrentTask { $0?.cancel() } }
          return clock.now
        }, sleep: { _ in }, jitterMilliseconds: { 0 }))
    _ = try await client.models.list()
    var params = basicParams
    params.maxTokens = 2000
    let result = await Task { try await client.chat.completions.create(params) }.result
    XCTAssertThrowsError(try result.get()) { error in
      XCTAssertTrue(error is BudgetExceededError, "\(error)")
      XCTAssertNotNil(requestKeysOf(error))
    }
    XCTAssertEqual(transport.requests(path: "/v1/chat/completions").count, 1)
  }

  func testMulDiv() {
    XCTAssertEqual(mulDiv(4500, 95 * 1_000_000, 600_000, times: 100), 7125)
    XCTAssertEqual(mulDiv(Int64.max, 95_000_000, 1, times: 100), nil)
    XCTAssertEqual(mulDiv(Int64.max / 2, 2, 1), Int64.max - 1)
    XCTAssertEqual(mulDiv(1, 1, 0), nil)
  }

  func testRetryAfterParsing() {
    XCTAssertEqual(parseRetryAfterMilliseconds("3"), 3000)
    XCTAssertEqual(parseRetryAfterMilliseconds(" 0.5 "), 500)
    XCTAssertNil(parseRetryAfterMilliseconds("Wed, 21 Oct 2026 07:28:00 GMT"))
    XCTAssertNil(parseRetryAfterMilliseconds("-1"))
    XCTAssertNil(parseRetryAfterMilliseconds(nil))
  }
}
