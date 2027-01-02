import Foundation
import XCTest

@testable import AIPay

final class MediaTests: XCTestCase {
  func testSettledImageStreamAndReceiptOnlyRecovery() async throws {
    let first = #"data: {"type":"image_generation.completed","image_index":0,"model":"i","created":1,"b64_json":"AQ==","media_type":"image/png"}"#
    let last = #"data: {"type":"image_generation.completed","image_index":1,"model":"i","created":1,"b64_json":"Ag==","media_type":"image/png","usage":{"image_count":2},"aipay":{"currency":"USD","cost_uusd":"27","request_id":"r","usage_event_id":"u"}}"#
    let replay = #"data: {"type":"image_generation.receipt","model":"i","aipay":{"currency":"USD","cost_uusd":"27","request_id":"r","usage_event_id":"u","replayed":true}}"#
    let end = "data: [DONE]\n\n"
    let stream = first + "\n\n" + last + "\n\n" + end
    @Sendable func response(_ text: String, _ mime: String = "text/event-stream; charset=utf-8") -> AIPayHTTPResponse {
      let bytes = Data(text.utf8)
      return AIPayHTTPResponse(
        status: 200, headers: ["Content-Type": mime], body: bodyStream([bytes.prefix(7), bytes.dropFirst(7)])
      )
    }
    let http = MockTransport([
      { response(stream.replacingOccurrences(of: "\n", with: "\r\n")) },
      { response(replay + "\n\n" + end) },
    ])
    let images = makeClient(http).images
    let generated = try await images.generate(model: "i", prompt: "sky", n: 2, idempotencyKey: "one", stream: true)
    XCTAssertEqual(generated.data.map(\.b64JSON), ["AQ==", "Ag=="])
    XCTAssertEqual(generated.aipay.costUUsd, "27")
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(http.requests.first?.body))?["stream"], true)
    let again = try await images.generate(
      model: "i", prompt: "sky", n: 2, idempotencyKey: "one",
      replayKey: generated.requestKeys.replayKey, stream: true
    )
    XCTAssertEqual(again.requestKeys, generated.requestKeys)
    XCTAssertEqual(again.aipay.replayed, true)
    XCTAssertTrue(again.data.isEmpty)
    let info = ImageGenerationInfo(raw: ["stream": true, "partial_images": false])
    XCTAssertEqual(info.stream, true)
    XCTAssertEqual(info.partialImages, false)
    for text in [
      first + "\n\n" + end, last + "\n\n" + end, first + "\n\n" + last + "\n\n",
      stream.replacingOccurrences(of: #""image_count":2"#, with: #""image_count":1"#),
      stream.replacingOccurrences(of: #""model":"i""#, with: #""model":"other""#),
      replay + "\n\n" + stream, stream + end, stream,
    ] {
      let bad = MockTransport([{ response(text, text == stream ? "application/json" : "text/event-stream") }])
      do {
        _ = try await makeClient(bad).images.generate(model: "i", prompt: "sky", n: 2, idempotencyKey: "one", stream: true)
        XCTFail("Expected a single complete receipt and an ordered stream")
      } catch {
        XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "one")
        XCTAssertNotNil(requestKeysOf(error)?.replayKey)
        XCTAssertEqual(bad.requests.count, 1)
      }
    }
  }

  func testNamedDeveloperAndRefusalHistory() throws {
    let response = try ChatCompletion(json: [
      "aipay":[:],"choices":[["message":["role":"assistant","refusal":"no"]]]
    ])
    let answer = try XCTUnwrap(response.choices.first?.message)
    var params = ChatParams(model: "model", messages: [
      .developer("task", name: "guide"), .assistant(replyingWith: answer),
      ChatMessage(role: .user, content: .text("why?"), name: "visitor")
    ])
    params.reasoning = .init(summary: "concise", context: "current_turn")
    let wire = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ChatRequestBody(params: params, stream: false)))
    let messages = try XCTUnwrap(wire["messages"]?.arrayValue)
    XCTAssertEqual(messages[0], ["role":"developer","name":"guide","content":"task"])
    XCTAssertEqual(messages[1]["refusal"], "no")
    XCTAssertEqual(messages[2]["name"], "visitor")
    XCTAssertEqual(wire["reasoning"], ["summary":"concise","context":"current_turn"])
  }

  func testWebSearchHintAndPath() throws {
    let hint = WebSearchLocation(city: "台北", country: "TW", timezone: "Asia/Taipei")
    var params = ChatParams(model: "model", messages: [])
    params.webSearch = WebSearchOptions(engine: "native", allowedDomains: ["docs.example.org/news"], userLocation: hint)
    let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ChatRequestBody(params: params, stream: false)))
    let wire = try XCTUnwrap(body["tools"]?.arrayValue?.first?["parameters"])
    XCTAssertEqual(wire["allowed_domains"], ["docs.example.org/news"])
    XCTAssertEqual(wire["user_location"], ["type": "approximate", "country": "TW", "city": "台北", "timezone": "Asia/Taipei"])
    var plugin = WebSearchPlugin(includeDomains: [], userLocation: hint)
    plugin.searchPrompt = "legacy"
    let encoded = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(plugin))
    XCTAssertEqual(encoded["user_location"], hint.json)
    XCTAssertEqual(encoded["include_domains"], [])
    XCTAssertEqual(encoded["search_prompt"], "legacy")
    XCTAssertTrue(try XCTUnwrap(ModelCapabilities(json: ["web_search":["native_filters":["user_location":"approximate"]]])).webSearchSupportsLocation)
    XCTAssertFalse(try XCTUnwrap(ModelCapabilities(json: [:])).webSearchSupportsLocation)
  }

  func testLegacySearchSizeAndCapabilities() throws {
    let caps = try XCTUnwrap(ModelCapabilities(json: [
      "tool_result_images": true,
      "tool_result_pdfs":["engines":["native","cloudflare-ai"],"default_engine":"native"],
      "web_search":["forms":["web_search_options"]], "parameters":["strict_tool_schemas":true]
    ]))
    XCTAssertTrue(caps.supportsWebSearchOptions)
    XCTAssertTrue(caps.supportsStrictToolSchemas)
    XCTAssertTrue(caps.supportsToolResultImages)
    XCTAssertEqual(caps.toolResultPdfEngines, [.native, .cloudflareAI])
    XCTAssertEqual(caps.defaultToolResultPdfEngine, .native)
    let fallback = try XCTUnwrap(ModelCapabilities(json: ["web_search":["engine":"native"]]))
    XCTAssertFalse(fallback.supportsWebSearchOptions)
    XCTAssertFalse(fallback.supportsStrictToolSchemas)
    XCTAssertFalse(fallback.supportsToolResultImages)
    XCTAssertTrue(fallback.toolResultPdfEngines.isEmpty)
    XCTAssertNil(fallback.defaultToolResultPdfEngine)
    for stream in [false, true] {
      var params = ChatParams(model: "model", messages: [])
      params.webSearchOptions = WebSearchContextOptions(searchContextSize: "high")
      let data = try JSONEncoder().encode(ChatRequestBody(params: params, stream: stream))
      let body = try JSONDecoder().decode(JSONValue.self, from: data)
      XCTAssertEqual(body["web_search_options"], ["search_context_size":"high"])
      XCTAssertNil(body["tools"])
      params.webSearchOptions = WebSearchContextOptions()
      let empty = try JSONEncoder().encode(ChatRequestBody(params: params, stream: stream))
      let standalone = try JSONDecoder().decode(JSONValue.self, from: empty)
      XCTAssertEqual(standalone["web_search_options"], [:])
      XCTAssertNil(standalone["tools"])
    }
  }

  func testExaSearchAndCatalog() throws {
    let old: (String?, String?, Int?, Int?, Int?, [String]?, [String]?) -> WebSearchOptions = WebSearchOptions.init
    XCTAssertEqual(old(nil, nil, 1, nil, nil, nil, nil), WebSearchOptions(maxUses: 1))
    XCTAssertNil(WebSearchOptions(searchContextSize: "medium").maxCharacters)
    var params = ChatParams(model: "model", messages: [])
    params.webSearch = WebSearchOptions(engine: "exa", mode: "auto", maxUses: 1, maxCharacters: 512, searchContextSize: "low", includeDomains: ["example.org"])
    let body = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ChatRequestBody(params: params, stream: false)))
    XCTAssertEqual(body["tools"], [["type":"web_search","parameters":[
      "engine":"exa","mode":"auto","max_uses":1,"max_characters":512,"search_context_size":"low","include_domains":["example.org"]]]])
    let native = try XCTUnwrap(ModelCapabilities(json: ["web_search":["engine":"native"]]))
    XCTAssertEqual(native.webSearchEngines, ["native"])
    XCTAssertNil(native.exaSearchPriceUSD())
    let caps = try XCTUnwrap(ModelCapabilities(json: ["web_search":[
      "engine":"native","engines":["native","exa"],"exa":[
        "text_only":false,"inputs":["text","file","image"],"pdf_engines":["native"],"inline_only":true,
        "modes":["auto":["per_search_retail_usd":"0.007"],"deep":["per_search_retail_usd":"0.012"]],
        "max_results_limit":10,"max_characters_limit":100000,"default_max_results":2,
        "default_max_characters":512,"max_input_tokens_per_round":4096]]]))
    XCTAssertEqual(caps.webSearchEngines, ["native","exa"])
    XCTAssertNil(caps.exaSearchPriceUSD(mode: "unlisted"))
    XCTAssertEqual(caps.exaSearchPriceUSD(), "0.007")
    XCTAssertEqual(caps.exaSearchPriceUSD(mode: "deep"), "0.012")
    XCTAssertNil(native.exaInputs)
    XCTAssertNil(native.exaInlineOnly)
    XCTAssertEqual(caps.exaTextOnly, false)
    XCTAssertEqual(caps.exaInputs, ["text","file","image"])
    XCTAssertEqual(caps.exaPDFEngines, ["native"])
    XCTAssertEqual(caps.exaInlineOnly, true)
    XCTAssertEqual(caps.exaMaxResults, 10)
    XCTAssertEqual(caps.exaMaxCharacters, 100000)
    XCTAssertEqual(caps.exaDefaultMaxResults, 2)
    XCTAssertEqual(caps.exaDefaultMaxCharacters, 512)
    XCTAssertEqual(caps.exaMaxInputTokensPerRound, 4096)
  }

  func testWebSearchAndOptionalDetails() throws {
    var params = ChatParams(model: "model", messages: [])
    params.tools = [.function(name: "lookup")]
    params.webSearch = WebSearchOptions(maxUses: 2, allowedDomains: ["example.org"])
    func encoded() throws -> JSONValue {
      try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(ChatRequestBody(params: params, stream: true)))
    }
    let tools = try XCTUnwrap(try encoded()["tools"]?.arrayValue)
    XCTAssertEqual(tools[0]["type"], "function")
    XCTAssertEqual(tools[1], ["type":"web_search","parameters":["max_uses":2,"allowed_domains":["example.org"]]])
    params.webSearch = nil
    params.plugins = [WebSearchPlugin(maxUses: 1)]
    XCTAssertEqual(try encoded()["plugins"], [["id":"web","max_uses":1]])
    let old = try ChatCompletion(json: ["aipay":[:]])
    XCTAssertNil(old.created)
    XCTAssertNil(old.usage.cachedTokens)
    XCTAssertNil(old.usage.reasoningTokens)
    XCTAssertNil(old.usage.inputAudioTokens)
    XCTAssertNil(old.usage.cacheWrite30mTokens)
    XCTAssertNil(old.usage.toolCallsExecuted)
    let reply = try ChatCompletion(json: [
      "aipay":[:], "created":1788000000, "usage":[
        "prompt_tokens_details":["cached_tokens":0,"cache_write_tokens":4],
        "completion_tokens_details":["reasoning_tokens":1],"server_tool_use_details":["web_search_requests":2]
      ], "choices":[["message":["annotations":[["type":"url_citation","url_citation":["url":"https://example.org/"]]]]]]
    ])
    XCTAssertEqual(reply.usage.created, 1788000000)
    XCTAssertEqual(reply.usage.cachedTokens, 0)
    XCTAssertEqual(reply.usage.cacheWriteTokens, 4)
    XCTAssertEqual(reply.usage.reasoningTokens, 1)
    XCTAssertEqual(reply.usage.webSearchRequests, 2)
    let details = ChatUsage(json: [
        "prompt_tokens": 3,
        "completion_tokens": 2,
        "total_tokens": 5,
        "prompt_tokens_details": [
          "cached_tokens": 0,
          "cache_write_tokens": 1,
          "audio_tokens": 1,
          "video_tokens": 2,
          "cache_write_tokens_details": [
            "ttl_12h_tokens": 0,
            "ttl_30m_tokens": 1
          ]
        ],
        "completion_tokens_details": [
          "reasoning_tokens": 1,
          "audio_tokens": 0,
          "image_tokens": 0,
          "accepted_prediction_tokens": 1,
          "rejected_prediction_tokens": 0
        ],
        "server_tool_use_details": [
          "web_search_requests": 1,
          "web_fetch_requests": 2,
          "tool_calls_requested": 3,
          "tool_calls_executed": 1
        ]
      ], created: nil)
    XCTAssertEqual(details.inputAudioTokens, 1)
    XCTAssertEqual(details.inputVideoTokens, 2)
    XCTAssertEqual(details.cacheWrite12hTokens, 0)
    XCTAssertEqual(details.cacheWrite30mTokens, 1)
    XCTAssertEqual(details.outputAudioTokens, 0)
    XCTAssertEqual(details.outputImageTokens, 0)
    XCTAssertEqual(details.acceptedPredictionTokens, 1)
    XCTAssertEqual(details.rejectedPredictionTokens, 0)
    XCTAssertEqual(details.webFetchRequests, 2)
    XCTAssertEqual(details.toolCallsRequested, 3)
    XCTAssertEqual(details.toolCallsExecuted, 1)
    XCTAssertEqual(reply.choices.first?.message.annotations?.first?.url, "https://example.org/")
  }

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

  func testChatPdfAnnotationAndPrice() async throws {
    let raw = #"{"type":"file","file":{"hash":"abcdefgh","name":"a.pdf","content":[{"type":"text","text":"hello"}]}}"#
    let attachment = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
    let reply = try ChatCompletion(json: ["aipay":[:], "choices":[["message":[
      "role":"assistant","content":"OK","annotations":[attachment]
    ]]]])
    let message = try XCTUnwrap(reply.choices.first?.message)
    XCTAssertEqual(message.fileAnnotations?.first?.fileHash, "abcdefgh")
    let file = ChatMessage.user([.file(fileData: "data:application/pdf;base64,JVBERg==", filename: "a.pdf")])
    var params = ChatParams(model: "fake/fake-mini", messages: [
      file, .assistant(replyingWith: message), .user("again")
    ])
    let parser = FileParserPlugin(engine: .cloudflareAI)
    params.fileParser = parser
    let capture = MockTransport([{ jsonResponse(200, completionJSON) }])
    _ = try await makeClient(capture).chat.completions.create(params)
    let body = try XCTUnwrap(capture.requests.first?.json)
    XCTAssertEqual(body["plugins"], [["id":"file-parser","pdf":["engine":"cloudflare-ai"]]])
    let history = try XCTUnwrap(body["messages"]?.arrayValue)
    XCTAssertEqual(history[1]["annotations"], [attachment])
    let frame = chunkFrame(delta: #"{"annotations":[\#(raw)]}"#)
    let transport = MockTransport([{ sseResponse([sseBody([frame, receiptFrame(), "[DONE]"])]) }])
    let stream = try await makeClient(transport).chat.completions.stream(params)
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    guard case .annotations(let links, let chunk) = events.first else { return XCTFail("Missing file event") }
    XCTAssertTrue(links.isEmpty)
    XCTAssertEqual(chunk.fileAnnotations, message.fileAnnotations)
    XCTAssertEqual(transport.requests.first?.json?["plugins"], parser.plugins)
    var response = ResponsesParams(model: "m", input: [["role":"user","content":[
      ["type":"input_file","file_data":"data:application/pdf;base64,JVBERg=="]
    ]]])
    response.plugins = FileParserPlugin(engine: .mistralOCR).plugins
    let wire = try JSONDecoder().decode(JSONValue.self, from: response.body(stream: false))
    XCTAssertEqual(wire["plugins"], [["id":"file-parser","pdf":["engine":"mistral-ocr"]]])
    let row = try XCTUnwrap(ModelInfo(json: ["id":"m","aipay":["pdf_input":[
      "engines":["native","cloudflare-ai","mistral-ocr"],"default_engine":"native",
      "ocr":["per_page_retail_uusd":"2000","maximum_pages_per_file":1000]
    ]]]))
    XCTAssertEqual(row.pdfInput?.defaultEngine, .native)
    XCTAssertEqual(row.pdfInput?.engines, [.native, .cloudflareAI, .mistralOCR])
    XCTAssertEqual(row.pdfInput?.perPageRetailUUsd, "2000")
    params.plugins = [WebSearchPlugin()]
    XCTAssertThrowsError(try JSONEncoder().encode(ChatRequestBody(params: params, stream: false)))
  }

  func testChatCacheOptionsAndMarkers() async throws {
    var response = ResponsesParams(model: "m", input: .string("hi"))
    response.tee = true
    response.requireParameters = true
    let wire = try JSONDecoder().decode(JSONValue.self, from: response.body(stream: false))
    XCTAssertEqual(wire.objectValue?["provider"], .object(["require_parameters": .bool(true), "tee": .bool(true)]))
    let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
    var params = basicParams
    params.promptCacheOptions = .init(mode: "explicit", ttl: "30m")
    params.messages = [.user([.promptCacheBreakpoint("shared", ttl: "30m"), .text("next")])]
    _ = try await makeClient(transport).chat.completions.create(params)
    let sent = try XCTUnwrap(transport.requests.first)
    XCTAssertNil(sent.json?["cache_control"])
    XCTAssertEqual(sent.json?["prompt_cache_options"], ["mode": "explicit", "ttl": "30m"])
    XCTAssertEqual(sent.json?["messages"], [["role": "user", "content": [
      ["type": "text", "text": "shared", "prompt_cache_breakpoint": ["mode": "explicit", "ttl": "30m"]],
      ["type": "text", "text": "next"]
    ]]])
  }

  func testChatOptionsAndAliasAfterBudgetShrink() async throws {
    let transport = MockTransport([
      { errorResponse(422, "budget_exceeded", details: #"{"max_affordable_uusd":"4500"}"#) },
      { jsonResponse(200, modelsJSON) },
      { jsonResponse(200, completionJSON) },
    ])
    var params = basicParams
    params.messages = [.user([.cached(.text("Hi"), ttl: "1h"), .cached(.text("next"))])]
    params.cacheControl = .init(ttl: "1h")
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
    XCTAssertEqual(last.json?["cache_control"], ["type": "ephemeral", "ttl": "1h"])
    XCTAssertNil(last.json?["prompt_cache_options"])
    XCTAssertThrowsError(try JSONEncoder().encode(ChatContentPart.cached(.cached(.text("Hi")))))
    XCTAssertThrowsError(try JSONEncoder().encode(ChatContentPart.cached(.promptCacheBreakpoint("a"))))
    XCTAssertEqual(last.json?["usage"], ["include": false])
    XCTAssertEqual(last.json?["stream_options"], ["include_usage": true])
  }

  func testTranscriptionPricesAndMultilingualInput() async throws {
    let mixed = try XCTUnwrap(ModelInfo(json: ["id":"m","aipay":["audio_transcription":[
      "alternate_rate":["when":"multilingual","reference_per_million_ms_uusd":"120000","retail_per_million_ms_uusd":"134400"]
    ]]])?.audioTranscription)
    XCTAssertEqual(mixed.alternateRate?.condition, "multilingual")
    XCTAssertEqual(mixed.alternateRate?.retailPerMillionMsUUsd, "134400")
    XCTAssertNil(mixed.tokenLimits)
    let metered = try XCTUnwrap(ModelInfo(json: ["id":"t","aipay":["audio_transcription":[
      "token_limits":["input":16000,"output":2000], "recommended_segment_seconds":540
    ]]])?.audioTranscription)
    XCTAssertEqual(metered.tokenLimits?.input, 16000)
    XCTAssertEqual(metered.tokenLimits?.output, 2000)
    XCTAssertEqual(metered.recommendedSegmentSeconds, 540)
    XCTAssertNil(mixed.recommendedSegmentSeconds)
    XCTAssertNil(metered.alternateRate)
    let transport = MockTransport([{
      jsonResponse(200, #"{"model":"m","aipay":\#(receiptJSON),"text":"Hi","usage":{"type":"duration","seconds":1}}"#)
    }])
    _ = try await makeClient(transport).audio.transcriptions.create(
      model: "m", inputAudio: .init(data: "AQI=", format: "wav"), language: "multi")
    XCTAssertEqual(transport.requests.first?.json?["language"]?.stringValue, "multi")
  }

  func testTranscriptionOptionsAndSpeakers() async throws {
    let model = try XCTUnwrap(ModelInfo(json: ["id":"m","aipay":["audio_transcription":[
      "timestamp_granularities":["word","segment"],"maximum_keyterms":100,"default_language":"en","diarize":true,"prompt_allowed":true,
      "maximum_keyterm_characters":100,"maximum_audio_seconds":60,"maximum_audio_bytes":1000,
      "response_formats":["json","verbose_json"],"audio_formats":["wav"]
    ]]]))
    let capabilities = try XCTUnwrap(model.audioTranscription)
    XCTAssertEqual(capabilities.timestampGranularities, ["word", "segment"])
    XCTAssertEqual(capabilities.promptAllowed, true)
    XCTAssertEqual(capabilities.defaultLanguage, "en")
    let restricted = try XCTUnwrap(ModelInfo(json: ["id":"m","aipay":["audio_transcription":["prompt_allowed":false]]]))
    XCTAssertEqual(restricted.audioTranscription?.promptAllowed, false)
    XCTAssertEqual(capabilities.maximumKeyterms, 100)
    XCTAssertEqual(capabilities.maximumKeytermCharacters, 100)
    XCTAssertTrue(capabilities.diarize)
    let transport = MockTransport([{
      jsonResponse(200, #"{"model":"m","aipay":\#(receiptJSON),"text":"Hi","usage":{"type":"duration","seconds":1},"words":[{"word":"Hi","speaker":0,"speaker_label":"speaker_0"}],"confidence":0.91,"language_confidence":0.98,"entities":[{"type":"greeting","text":"Hi","start_char":0,"end_char":2}],"segments":[]}"#)
    }])
    let call = try await makeClient(transport).audio.transcriptions.create(
      model: "m", inputAudio: .init(data: "AQI=", format: "wav"), responseFormat: "verbose_json",
      keyterms: ["AI Pay", "術語"], diarize: true, timestampGranularities: ["word","segment"],
      user: "u", sessionId: "local", trace: ["trace_id":"marker"])
    XCTAssertEqual(call.words?.first?["speaker_label"]?.stringValue, "speaker_0")
    XCTAssertEqual(call.confidence, 0.91)
    XCTAssertEqual(call.languageConfidence, 0.98)
    XCTAssertEqual(call.entities?.first?["end_char"]?.intValue, 2)
    XCTAssertEqual(call.segments, [])
    XCTAssertEqual(transport.requests.first?.json, ["model":"m","input_audio":["data":"AQI=","format":"wav"],
      "response_format":"verbose_json","keyterms":["AI Pay","術語"],"timestamp_granularities":["word","segment"],"diarize":true,"user":"u","session_id":"local","trace":["trace_id":"marker"]])
  }

  func testOptionalTranscriptionTokenCounts() async throws {
    let cases: [(String, [Int]?)] = [
      (#""input_tokens":650,"output_tokens":0,"total_tokens":650"#, [650, 0, 650]),
      (#""input_tokens":89,"output_tokens":10,"total_tokens":99"#, [89, 10, 99]),
      (#""input_tokens":89,"output_tokens":10"#, nil),
      (#""input_tokens":89,"output_tokens":10,"total_tokens":100"#, nil),
      (#""input_tokens":-1,"output_tokens":10,"total_tokens":9"#, nil),
      (#""input_tokens":true,"output_tokens":10,"total_tokens":11"#, nil),
      (#""input_tokens":"89","output_tokens":10,"total_tokens":99"#, nil),
      (#""input_tokens":1.5,"output_tokens":1.5,"total_tokens":3"#, nil),
      (#""input_tokens":9007199254740992,"output_tokens":0,"total_tokens":9007199254740992"#, nil),
    ]
    for (counts, expected) in cases {
      let transport = MockTransport([
        { jsonResponse(200, #"{"model":"m","aipay":\#(receiptJSON),"text":"Hi","usage":{"type":"duration","seconds":1.125,\#(counts)}}"#) },
      ])
      let api = makeClient(transport).audio.transcriptions
      let result = try await api.create(model: "m", inputAudio: TranscriptionAudio(bytes: Data([1, 2]), format: "wav"))
      XCTAssertEqual(result.text, "Hi")
      XCTAssertEqual(result.seconds, 1.125)
      XCTAssertEqual(result.inputTokens, expected?[0])
      XCTAssertEqual(result.outputTokens, expected?[1])
      XCTAssertEqual(result.totalTokens, expected?[2])
      XCTAssertEqual(transport.requests.count, 1)
    }
  }

  func testTranscriptionAndReceiptOnlyReplay() async throws {
    let replay = receiptJSON.replacingOccurrences(of: "false", with: "true")
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"m","aipay":\#(receiptJSON),"text":"","usage":{"type":"duration","seconds":1.125}}"#) },
      { jsonResponse(200, #"{"model":"m","aipay":\#(replay)}"#) },
    ])
    let api = makeClient(transport).audio.transcriptions
    let input = TranscriptionAudio(bytes: Data([1, 2]), format: "wav")
    let call = try await api.create(model: "m", inputAudio: input, language: "zh", prompt: "嗨", responseFormat: "verbose_json", provider: .zeroDataRetention)
    XCTAssertEqual(call.text, "")
    XCTAssertEqual(call.seconds, 1.125)
    XCTAssertEqual(call.aipay.costUUsd, "1234")
    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.url.path, "/v1/audio/transcriptions")
    XCTAssertEqual(request.header("Authorization"), "Bearer token-abc")
    XCTAssertNil(request.header("Replay-Key"))
    XCTAssertEqual(request.json, ["model": "m", "input_audio": ["format": "wav", "data": "AQI="],
                                  "language": "zh", "prompt": "嗨", "response_format": "verbose_json", "provider": ["zdr": true]])
    let second = try await api.create(model: "m", inputAudio: input, language: "zh", prompt: "嗨",
                                      responseFormat: "verbose_json", idempotencyKey: call.requestKeys.idempotencyKey, provider: .zeroDataRetention)
    XCTAssertNil(second.text)
    XCTAssertEqual(second.aipay.replayed, true)
    XCTAssertEqual(second.requestKeys, call.requestKeys)
  }

  func testImageReadsGif() async throws {
    let transport = MockTransport([{
      jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBADs=","media_type":"image/gif"}],"aipay":\#(receiptJSON)}"#)
    }])
    let result = try await makeClient(transport).images.generate(model: "i", prompt: "sky")
    XCTAssertEqual(result.data.first?.mediaType, "image/gif")
  }

  func testImagePixelOptionsAndBilledSelection() async throws {
    let receipt = String(receiptJSON.dropLast()) + #","image_pricing":{"requested_images":1,"basis":"invoice","unallocated_prompt_tokens":613,"size":"1024x1024","quality":"high","quality_selected_by_aipay":false}}"#
    let transport = MockTransport([{
      jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"AQI=","media_type":"image/png"}],"aipay":\#(receipt)}"#)
    }])
    let result = try await makeClient(transport).images.generate(
      model: "i", prompt: "sky", outputFormat: "webp", size: "1024x1024",
      quality: "high", outputCompression: 0
    )
    XCTAssertEqual(transport.requests.count, 1)
    let expected = #"{"model":"i","prompt":"sky","size":"1024x1024","quality":"high","output_format":"webp","output_compression":0}"#
    XCTAssertEqual(transport.requests.first?.json, try JSONDecoder().decode(JSONValue.self, from: Data(expected.utf8)))
    let billed = try XCTUnwrap(result.aipay.imagePricing)
    XCTAssertEqual(billed.basis, "invoice")
    XCTAssertEqual(billed.unallocatedPromptTokens, 613)
    XCTAssertEqual(billed.qualitySelectedByAIPay, false)
    XCTAssertNil(billed.lowerPriceApplied)
    let lower = ImagePricing(raw: .object(["basis": .string("measured"), "lower_price_applied": .bool(true)]))
    XCTAssertEqual(lower.lowerPriceApplied, true)
    XCTAssertEqual(billed.size, "1024x1024")
    let options = #"{"billing":"tokens","qualities":["low","medium","high"],"quality_fallback":["high","medium","low"],"output_compression":true,"pixel_size":{"multiple":16,"automatic_size_maximum_images_by_format":{"webp":3}}}"#
    let menu = ImageGenerationInfo(raw: try JSONDecoder().decode(JSONValue.self, from: Data(options.utf8)))
    XCTAssertEqual(menu.billing, "tokens")
    XCTAssertEqual(menu.qualityFallback, ["high", "medium", "low"])
    XCTAssertEqual(menu.pixelSize?.multiple, 16)
    XCTAssertEqual(menu.pixelSize?.maximumImagesAtAutomaticSize(format: "webp"), 3)
    XCTAssertEqual(menu.supportsOutputCompression, true)
    let tiers = #"{"billing":"tokens","output_tokens_per_image":[{"resolution":"1K","tokens":1120},{"resolution":"2K","tokens":1120}]}"#
    let fixed = ImageGenerationInfo(raw: try JSONDecoder().decode(JSONValue.self, from: Data(tiers.utf8)))
    XCTAssertEqual(fixed.outputTokensPerImage(at: "2K"), 1120)
    XCTAssertNil(fixed.outputTokensPerImage(at: "4K"))
    XCTAssertNil(fixed.pixelSize)
  }

  func testMegapixelMenuIncludesTheSeparateInputPriceAndSizeLimit() throws {
    let menu = ImageGenerationInfo(raw: try JSONDecoder().decode(JSONValue.self, from: Data(#"{"billing":"megapixel","usd_per_output_megapixel":"0.06","usd_per_input_megapixel":"0.06","inline_references_only":true,"maximum_reference_pixels":1000000,"default_pixel_size":"1024x1024","pixel_size":{"minimum_side":64,"maximum_pixels":4000000}}"#.utf8)))
    XCTAssertEqual(menu.billing, "megapixel")
    XCTAssertEqual(menu.usdPerOutputMegapixel, "0.06")
    XCTAssertEqual(menu.usdPerInputMegapixel, "0.06")
    XCTAssertEqual(menu.inlineReferencesOnly, true)
    XCTAssertEqual(menu.maximumReferencePixels, 1_000_000)
    XCTAssertEqual(menu.defaultPixelSize, "1024x1024")
    XCTAssertEqual(menu.pixelSize?.minimumSide, 64)
    XCTAssertEqual(menu.pixelSize?.maximumPixels, 4_000_000)
  }

  func testReferenceOnlyEditOmitsPromptAndReadsTierPrice() async throws {
    let menu = ImageGenerationInfo(raw: try JSONDecoder().decode(JSONValue.self, from: Data(#"{"billing":"per_image","prompt_input":"omitted","minimum_reference_images":1,"maximum_images_with_references":1,"tier_prices":[{"resolution":null,"quality":null,"usd_per_image":"0.035","reference":{"unit":"request","usd":"0.005"}}]}"#.utf8)))
    XCTAssertEqual(menu.promptInput, "omitted")
    XCTAssertEqual(menu.minimumReferenceImages, 1)
    let row = try XCTUnwrap(menu.tierPrices.first)
    XCTAssertNil(row.resolution)
    XCTAssertEqual(row.usdPerImage, "0.035")
    XCTAssertEqual(row.referenceUnit, "request")
    XCTAssertEqual(row.referenceUSD, "0.005")
    let transport = MockTransport([{
      jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"AQI=","media_type":"image/png"}],"aipay":\#(receiptJSON)}"#)
    }])
    let api = makeClient(transport).images
    do {
      _ = try await api.generate(model: "i")
      XCTFail("Missing input should be rejected locally")
    } catch MediaError.invalidInput {}
    let ref = ImageReference(url: "https://cdn.example.org/photo.jpg")
    _ = try await api.generate(model: "i", inputReferences: [ref])
    XCTAssertEqual(transport.requests.count, 1)
    let sent = try XCTUnwrap(transport.requests.first)
    let expected = #"{"model":"i","input_references":[{"type":"image_url","image_url":{"url":"https://cdn.example.org/photo.jpg"}}]}"#
    XCTAssertEqual(sent.json, try JSONDecoder().decode(JSONValue.self, from: Data(expected.utf8)))
  }

  func testEditImageEncodesAllParametersAndReadsDeliveryLimits() async throws {
    let transport = MockTransport([{
      jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"AQI=","media_type":"image/png"}],"aipay":\#(receiptJSON)}"#)
    }])
    let api = makeClient(transport).images
    let ref = ImageReference(url: "https://cdn.example.org/photo.jpg")
    let result = try await api.generate(
      model: "i", prompt: "sky", n: 1, aspectRatio: "1:1", outputFormat: "png", provider: .zeroDataRetention,
      inputReferences: [ref], resolution: "1K", size: "1K", background: "transparent", seed: 0,
      responseFormat: "url", user: "u", quality: "auto", style: "natural", moderation: "auto",
      outputCompression: 0, stream: false, requireParameters: false,
      imageEditDetails: [ImageEditDetail(format: "openai-images-v1", data: "opaque", id: "test")],
      sessionId: "local", trace: ["trace_id":"marker"]
    )
    XCTAssertEqual(result.data.count, 1)
    let sent = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(sent.url.path, "/v1/images")
    let recovery = try XCTUnwrap(result.requestKeys.replayKey)
    XCTAssertEqual(sent.header("Replay-Key"), recovery)
    let expected = #"{"model":"i","prompt":"sky","n":1,"provider":{"zdr":true,"require_parameters":false},"aspect_ratio":"1:1","output_format":"png","input_references":[{"type":"image_url","image_url":{"url":"https://cdn.example.org/photo.jpg"}}],"resolution":"1K","size":"1K","background":"transparent","seed":0,"response_format":"url","user":"u","session_id":"local","trace":{"trace_id":"marker"},"quality":"auto","style":"natural","moderation":"auto","output_compression":0,"stream":false,"image_edit_details":[{"type":"image_edit.encrypted","format":"openai-images-v1","data":"opaque","id":"test"}]}"#
    XCTAssertEqual(sent.json, try JSONDecoder().decode(JSONValue.self, from: Data(expected.utf8)))
    let menu = ImageGenerationInfo(raw: [
      "max_reference_images": 3, "seed": true, "resolutions": ["1K","2K"],
      "batch_resolution": "1K", "maximum_images_without_edit_ratio": 1,
      "resolution_limits": [["resolution": "2K", "maximum_images": 1, "by_format": ["png": 1, "jpeg": 4]]],
    ])
    XCTAssertEqual(menu.maxReferenceImages, 3)
    XCTAssertEqual(menu.batchResolution, "1K")
    XCTAssertEqual(menu.maximumImagesWithoutEditRatio, 1)
    XCTAssertEqual(menu.seed, true)
    XCTAssertEqual(menu.maximumImages(at: "2K"), 1)
    XCTAssertEqual(menu.maximumImages(at: "2K", format: "jpeg"), 4)
    XCTAssertNil(menu.maximumImages(at: "4K"))
  }

  func testLargeImageAndTotalLimit() async throws {
    for extra in ["", #",{"b64_json":"AA==","media_type":"image/png"}"#] {
      let transport = MockTransport([
        {
          let data = String(repeating: "A", count: 16_777_216)
          return jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"\#(data)","media_type":"image/webp"}\#(extra)],"aipay":\#(receiptJSON)}"#)
        }
      ])
      do {
        let result = try await makeClient(transport).images.generate(model: "i", prompt: "sky", n: 2)
        XCTAssertTrue(extra.isEmpty)
        XCTAssertEqual(result.data.first?.b64JSON.utf8.count, 16_777_216)
      } catch {
        XCTAssertFalse(extra.isEmpty)
        XCTAssertNotNil(requestKeysOf(error)?.replayKey)
      }
      XCTAssertEqual(transport.requests.count, 1)
    }
  }

  func testEmbeddingWidthMayDifferOnlyWithAnExplicitIgnoredParameter() async throws {
    let wide = #"[{"object":"embedding","index":0,"embedding":"AACAPwAAAEA="}]"#
    let ignored = String(receiptJSON.dropLast()) + #","ignored_parameters":["dimensions"]}"#
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"e","object":"list","data":\#(wide),"aipay":\#(ignored)}"#) },
      { jsonResponse(200, #"{"model":"e","object":"list","data":\#(wide),"aipay":\#(receiptJSON)}"#) },
    ])
    let api = makeClient(transport).embeddings
    let delivered = try await api.createBatch(model: "e", inputs: ["a"], dimensions: 1)
    XCTAssertEqual(delivered.dimensions, 2)
    XCTAssertEqual(delivered.vectors, [[1, 2]])
    do {
      _ = try await api.createBatch(model: "e", inputs: ["a"], dimensions: 1, idempotencyKey: "same")
      XCTFail("accepted an unexplained width change")
    } catch {
      XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "same")
    }
    XCTAssertEqual(transport.requests.count, 2)
  }

  func testEmbeddingBatchAndGroupPreserveLocations() async throws {
    let replay = receiptJSON.replacingOccurrences(of: "false", with: "true")
    let flat = #"[{"object":"embedding","index":1,"embedding":"AAAAQA=="},{"object":"embedding","index":0,"embedding":"AACAPw=="}]"#
    let grouped = #"[{"object":"embedding","index":2,"document_index":1,"embedding":"AABAQA=="},{"object":"embedding","index":0,"document_index":0,"embedding":"AACAPw=="},{"object":"embedding","index":1,"document_index":0,"embedding":"AAAAQA=="}]"#
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"e","object":"list","data":\#(flat),"aipay":\#(receiptJSON)}"#) },
      { jsonResponse(200, #"{"model":"e","object":"list","data":\#(grouped),"aipay":\#(receiptJSON)}"#) },
      { jsonResponse(200, #"{"model":"e","object":"list","data":[],"aipay":\#(replay)}"#) },
    ])
    let api = makeClient(transport).embeddings
    let batch = try await api.createBatch(model: "e", inputs: ["a", "b"], dimensions: 1, inputType: "query")
    XCTAssertEqual(batch.vectors, [[1], [2]])
    XCTAssertEqual(batch.dimensions, 1)
    XCTAssertEqual(transport.requests.first?.json, [
      "model": "e", "input": ["a", "b"], "encoding_format": "base64", "dimensions": 1, "input_type": "query",
    ])
    let groups = [["one", "two"], ["three"]]
    let output = try await api.createGrouped(model: "e", documents: groups)
    XCTAssertEqual(output.documents, [[[1], [2]], [[3]]])
    XCTAssertEqual(transport.requests.last?.json, [
      "model": "e", "input": [["one", "two"], ["three"]], "input_type": "document", "encoding_format": "base64",
    ])
    let receipt = try await api.createGrouped(model: "e", documents: groups)
    XCTAssertTrue(receipt.documents.isEmpty)
    XCTAssertNil(receipt.dimensions)
    XCTAssertEqual(transport.requests.count, 3)
    let row = try XCTUnwrap(ModelInfo(json: [
      "id": "e", "aipay": ["operation": "embeddings", "embedding": [
        "dimensions": 384, "dimensions_parameter": true, "batch": true,
        "contextual_documents": true, "max_batch_size_base64": 512,
      ]],
    ]))
    XCTAssertEqual(row.embeddingDimensions, 384)
    XCTAssertTrue(row.supportsEmbeddingDimensions)
    XCTAssertTrue(row.supportsGroupedEmbeddings)
    XCTAssertTrue(row.supportsBatchEmbeddings)
    XCTAssertEqual(row.maxEmbeddingBatchSize, 512)
  }

  func testEmbeddingBatchNeverReturnsPartialOrInvalidData() async throws {
    let first = #"{"object":"embedding","index":0,"document_index":0,"embedding":"AACAPw=="}"#
    for rows in [
      first, first + "," + first,
      first + #",{"object":"embedding","index":1,"document_index":0,"embedding":"AAAAQA=="}"#,
      first + #",{"object":"embedding","index":1,"embedding":"AAAAQA=="}"#,
      first + #",{"object":"embedding","index":1,"document_index":1,"embedding":"AACAfw=="}"#,
      first + #",{"object":"embedding","index":1,"document_index":1,"embedding":"AAA="}"#,
      first + #",{"object":"embedding","index":1,"document_index":1,"embedding":"AAAAQAAAAEA="}"#,
      first + #",{"object":"embedding","index":2,"document_index":1,"embedding":"AAAAQA=="}"#,
    ] {
      let transport = MockTransport([
        { jsonResponse(200, #"{"model":"e","object":"list","data":[\#(rows)],"aipay":\#(receiptJSON)}"#) }
      ])
      do {
        _ = try await makeClient(transport).embeddings.createGrouped(
          model: "e", documents: [["one"], ["two"]], idempotencyKey: "same")
        XCTFail("expected invalid response")
      } catch {
        XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "same")
        XCTAssertEqual(transport.requests.count, 1)
      }
    }
  }

  func testEmbeddingBatchLargeResultUsesOnePost() async throws {
    let encoded = Data(repeating: 0, count: 4096).base64EncodedString()
    let rows = (0..<300).map {
      #"{"object":"embedding","index":\#($0),"embedding":"\#(encoded)"}"#
    }.joined(separator: ",")
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"e","object":"list","data":[\#(rows)],"aipay":\#(receiptJSON)}"#) }
    ])
    let result = try await makeClient(transport).embeddings.createBatch(
      model: "e", inputs: Array(repeating: "x", count: 300), dimensions: 1024)
    XCTAssertEqual(result.vectors.count, 300)
    XCTAssertEqual(result.vectors.last?.count, 1024)
    XCTAssertEqual(transport.requests.count, 1)
  }

  func testVectorAndImage() async throws {
    let transport = MockTransport([
      { jsonResponse(200, #"{"model":"e","object":"list","data":[{"object":"embedding","index":0,"embedding":[0.25,-1]}],"aipay":\#(receiptJSON)}"#) },
      { jsonResponse(200, #"{"model":"i","created":1,"data":[{"b64_json":"AQI=","media_type":"image/png"}],"usage":{"image_count":1},"aipay":\#(receiptJSON)}"#) },
    ])
    let client = makeClient(transport)
    let vector = try await client.embeddings.create(model: "e", input: "abc", encodingFormat: "float", inputType: "query", provider: .zeroDataRetention,
      user: "u", sessionId: "local", trace: ["trace_id":"marker"])
    XCTAssertEqual(vector.data.first?.embedding, [0.25, -1])
    XCTAssertEqual(transport.requests.first?.url.path, "/v1/embeddings")
    XCTAssertEqual(transport.requests.first?.json, ["model": "e", "input": "abc", "encoding_format": "float", "input_type": "query", "provider": ["zdr": true], "user":"u","session_id":"local","trace":["trace_id":"marker"]])
    XCTAssertNil(vector.requestKeys.replayKey)
    let image = try await client.images.generate(model: "i", prompt: "sky", n: 2, aspectRatio: "1:1", outputFormat: "png", replayKey: generateReplayKey(), provider: .zeroDataRetention)
    XCTAssertEqual(image.data.first?.b64JSON, "AQI=")
    let request = try XCTUnwrap(transport.requests.last)
    XCTAssertEqual(request.url.path, "/v1/images")
    XCTAssertEqual(request.json, ["model": "i", "prompt": "sky", "n": 2, "aspect_ratio": "1:1", "output_format": "png", "provider": ["zdr": true]])
    let replay = try XCTUnwrap(image.requestKeys.replayKey)
    XCTAssertEqual(request.header("Replay-Key"), replay)
    XCTAssertFalse(String(reflecting: image.requestKeys).contains(replay))
  }

  func testResponseCancellationPreservesBothRecoveryKeys() async throws {
    let transport = MockTransport([{
      AIPayHTTPResponse(status: 200, headers: ["Content-Type": "application/json"],
        body: bodyStream([], failure: CancellationError()))
    }])
    do {
      _ = try await makeClient(transport).images.generate(model: "i", prompt: "sky", idempotencyKey: "same")
      XCTFail("A cancelled body cannot supply an image")
    } catch let error as AIPayTransportError {
      XCTAssertTrue(error.underlying is CancellationError)
      XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "same")
      XCTAssertNotNil(requestKeysOf(error)?.replayKey)
      XCTAssertEqual(requestKeysOf(error)?.replayKey, transport.requests.first?.header("Replay-Key"))
    }
    XCTAssertEqual(transport.requests.count, 1)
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
