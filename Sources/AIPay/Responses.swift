import Foundation

/// One stateless Responses request. Use a string or an array of input items.
/// Pass the conversation again on each turn. The service accepts only store=false,
/// background=false and no previous response identifier.
public struct ResponsesParams: Sendable {
  /// An explicit primary takes precedence over the ordered list.
  private var primary: String?
  public var model: String {
    get { primary ?? models?.arrayValue?.first?.stringValue ?? "" }
    set { primary = newValue }
  }
  public var input: JSONValue

  /// For a user message or tool output. Send a PDF data URL or a supported public HTTPS link.
  public static func inputPdf(source: String, filename: String? = nil) -> JSONValue {
    let key = source.prefix(8).lowercased() == "https://" ? "file_url" : "file_data"
    var part: [String: JSONValue] = ["type": "input_file", key: .string(source)]
    if let filename { part["filename"] = .string(filename) }
    return .object(part)
  }

  /// Add this content part to a user message. Public watch URLs require ModelInfo.youtubeInput.
  public static func inputVideo(
    url: String, startOffset: String? = nil, endOffset: String? = nil,
    fps: Double? = nil, processing: ChatOpenValue? = nil
  ) -> JSONValue {
    var part: [String: JSONValue] = ["type": "input_video", "video_url": .string(url)]
    if let startOffset { part["start_offset"] = .string(startOffset) }
    if let endOffset { part["end_offset"] = .string(endOffset) }
    if let fps { part["fps"] = .number(fps) }
    if let processing { part["processing"] = .string(processing.rawValue) }
    return .object(part)
  }

  public var instructions: String?
  public var maxOutputTokens: Int?
  public var store: Bool?
  public var background: Bool?
  public var previousResponseId: JSONValue?
  public var temperature: Double?
  public var topP: Double?
  public var topK: Int?
  public var stop: JSONValue?
  public var frequencyPenalty: Double?
  public var presencePenalty: Double?
  public var provider: ProviderPrivacy?
  /// Reject unsupported cache settings before a hold.
  public var requireParameters: Bool?
  /// Select the separately priced :tee variant alongside any provider restrictions.
  public var tee: Bool = false
  public var serviceTier: String?
  public var metadata: JSONValue?
  public var clientMetadata: [String: String]?
  public var reasoning: JSONValue?
  public var text: JSONValue?
  public var tools: [JSONValue]?
  public var toolChoice: JSONValue?

  /// Group client functions and custom tools by name.
  public static func toolNamespace(_ name: String, description: String, tools: [JSONValue]) -> JSONValue {
    ["type": "namespace", "name": .string(name), "description": .string(description), "tools": .array(tools)]
  }

  /// Insert client tools at this point in the input history.
  public static func additionalTools(_ tools: [JSONValue], role: String = "developer") -> JSONValue {
    ["type": "additional_tools", "role": .string(role), "tools": .array(tools)]
  }

  /// Report a result only after your app has decided whether to run the call.
  public static func customToolResult(callId: String, output: String) -> JSONValue {
    ["type": "custom_tool_call_output", "call_id": .string(callId), "output": .string(output)]
  }

  /// A later notification can echo the original name and call ID.
  public static func customToolResult(callId: String, output: String, name: String) -> JSONValue {
    ["type": "custom_tool_call_output", "call_id": .string(callId), "output": .string(output),
     "name": .string(name)]
  }

  /// Use input_text, input_image with supportsToolResultImages, or inputPdf with toolResultPdfEngines.
  public static func customToolResult(callId: String, output: [JSONValue], name: String? = nil) -> JSONValue {
    toolResult("custom_tool_call_output", callId: callId, output: .array(output), name: name)
  }

  public static func functionToolResult(callId: String, output: String, name: String? = nil) -> JSONValue {
    toolResult("function_call_output", callId: callId, output: .string(output), name: name)
  }

  /// Use input_text, input_image with supportsToolResultImages, or inputPdf with toolResultPdfEngines.
  public static func functionToolResult(callId: String, output: [JSONValue], name: String? = nil) -> JSONValue {
    toolResult("function_call_output", callId: callId, output: .array(output), name: name)
  }

  private static func toolResult(
    _ type: String, callId: String, output: JSONValue, name: String?
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "type": .string(type), "call_id": .string(callId), "output": output
    ]
    if let name { fields["name"] = .string(name) }
    return .object(fields)
  }

  /// Report an actual outcome. Set completed to false when declining a proposal.
  public static func applyPatchResult(
    callId: String, completed: Bool, output: String? = nil
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "type": .string("apply_patch_call_output"), "call_id": .string(callId),
      "status": .string(completed ? "completed" : "failed")
    ]
    if let output { fields["output"] = .string(output) }
    return .object(fields)
  }

  /// Pass distinct declared function names, including any deferred functions that can be found.
  public static func allowedTools(_ names: [String], required: Bool = false) -> JSONValue {
    .object([
      "type": .string("allowed_tools"),
      "mode": .string(required ? "required" : "auto"),
      "tools": .array(names.map { .object(["type": .string("function"), "name": .string($0)]) })
    ])
  }
  public var parallelToolCalls: Bool?
  public var truncation: String?
  public var include: [String]?
  public var topLogprobs: Int?
  public var modalities: [String]?
  public var maxToolCalls: Int?
  public var cacheControl: JSONValue?
  public var user: String?
  public var promptCacheKey: String?
  public var promptCacheRetention: String?
  public var promptCacheOptions: JSONValue?
  public var safetyIdentifier: String?
  public var sessionId: String?
  public var continuationReceipt: String?
  public var trace: JSONValue?
  public var streamOptions: JSONValue?
  public var accessPrograms: JSONValue?
  public var contextManagement: JSONValue?
  public var conversation: JSONValue?
  public var debug: JSONValue?
  public var deferredTools: JSONValue?
  public var imageConfig: JSONValue?
  public var models: JSONValue?
  public var plugins: JSONValue?
  public var textPlugins: [TextPlugin]?
  public var transforms: [TextTransform]?
  public var prompt: JSONValue?
  public var route: JSONValue?
  public var stopServerToolsWhen: JSONValue?
  public var idempotencyKey: String?
  public var replayKey: String?
  /// Optional "fast" alias for priority. Omit both preferences to keep standard pricing.
  public var speed: String? = nil
  /// Entity names and extraction instructions for a ScaleDown model.
  public var scaledownEntities: [String: String]? = nil

  /// Uses the first name as primary without adding a separate model field.
  public init(models: [String], input: JSONValue, maxOutputTokens: Int? = nil) {
    self.models = .array(models.map(JSONValue.string))
    self.input = input
    self.maxOutputTokens = maxOutputTokens
  }

  public init(model: String, input: JSONValue, maxOutputTokens: Int? = nil) {
    self.primary = model
    self.input = input
    self.maxOutputTokens = maxOutputTokens
  }

  fileprivate var candidates: Set<String> {
    let names = models?.arrayValue?.compactMap { $0.stringValue } ?? []
    return inferenceCandidates(primary, choices: names, tee: tee)
  }

  func body(stream: Bool) throws -> Data {
    var body: [String: JSONValue] = [
      "input": input, "stream": .bool(stream),
    ]
    body["model"] = primary.map(JSONValue.string)
    body["instructions"] = instructions.map(JSONValue.string)
    body["max_output_tokens"] = maxOutputTokens.map { .number(Double($0)) }
    body["store"] = store.map(JSONValue.bool)
    body["background"] = background.map(JSONValue.bool)
    body["previous_response_id"] = previousResponseId
    body["temperature"] = temperature.map(JSONValue.number)
    body["top_p"] = topP.map(JSONValue.number)
    body["top_k"] = topK.map { .number(Double($0)) }
    body["stop"] = stop
    body["frequency_penalty"] = frequencyPenalty.map(JSONValue.number)
    body["presence_penalty"] = presencePenalty.map(JSONValue.number)
    body["provider"] = inferenceProvider(
      provider, tee: tee, requireParameters: requireParameters, scaledownEntities: scaledownEntities
    )
    body["service_tier"] = serviceTier.map(JSONValue.string)
    body["speed"] = speed.map(JSONValue.string)
    body["metadata"] = metadata
    body["client_metadata"] = clientMetadata.map { .object($0.mapValues(JSONValue.string)) }
    body["reasoning"] = reasoning
    body["text"] = text
    body["tools"] = tools.map(JSONValue.array)
    body["tool_choice"] = toolChoice
    body["parallel_tool_calls"] = parallelToolCalls.map(JSONValue.bool)
    body["truncation"] = truncation.map(JSONValue.string)
    body["include"] = include.map { .array($0.map(JSONValue.string)) }
    body["top_logprobs"] = topLogprobs.map { .number(Double($0)) }
    body["modalities"] = modalities.map { .array($0.map(JSONValue.string)) }
    body["max_tool_calls"] = maxToolCalls.map { .number(Double($0)) }
    body["cache_control"] = cacheControl
    body["user"] = user.map(JSONValue.string)
    body["prompt_cache_key"] = promptCacheKey.map(JSONValue.string)
    body["prompt_cache_retention"] = promptCacheRetention.map(JSONValue.string)
    body["prompt_cache_options"] = promptCacheOptions
    body["safety_identifier"] = safetyIdentifier.map(JSONValue.string)
    body["session_id"] = sessionId.map(JSONValue.string)
    body["continuation_receipt"] = continuationReceipt.map(JSONValue.string)
    body["trace"] = trace
    body["stream_options"] = streamOptions
    body["access_programs"] = accessPrograms
    body["context_management"] = contextManagement
    body["conversation"] = conversation
    body["debug"] = debug
    body["deferred_tools"] = deferredTools
    body["image_config"] = imageConfig
    body["models"] = models
    body["plugins"] = try mergedTextPlugins(plugins, textPlugins)
    body["transforms"] = transforms.map { .array($0.map { .string($0.rawValue) }) }
    body["prompt"] = prompt
    body["route"] = route
    body["stop_server_tools_when"] = stopServerToolsWhen
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

public struct ResponsesUsage: Sendable, Equatable {
  public var deferredToolsDetails: DeferredToolsDetails? { DeferredToolsDetails(raw["deferred_tools_details"]) }
  /// Input already includes cache reads and writes. Output includes reasoning.
  public let inputTokens: Int
  public let outputTokens: Int
  public let totalTokens: Int
  public let raw: JSONValue

  fileprivate init?(_ value: JSONValue?) {
    guard let value, let input = value["input_tokens"]?.intValue, input >= 0,
      let output = value["output_tokens"]?.intValue, output >= 0,
      let total = value["total_tokens"]?.intValue, input <= total, total - input == output
    else { return nil }
    inputTokens = input
    outputTokens = output
    totalTokens = total
    raw = value
  }
}

private struct InvalidResponsesReply: Error {}

public struct ResponsesResponse: Sendable {
  public var toolChoice: JSONValue? { raw["tool_choice"] }
  public var serviceTier: String? { raw["service_tier"]?.stringValue }
  public let id: String
  public let model: String
  /// A receipt-only replay has no output, status or usage.
  public let receiptOnly: Bool
  public let status: String?
  public let output: [JSONValue]?
  /// Proposed operations to review. Neither status means an edit was applied.
  public var applyPatchCalls: [JSONValue] {
    guard status == "completed" else { return [] }
    return (output ?? []).filter { item in
      guard item["type"] == "apply_patch_call",
        item["status"] == "completed" || item["status"] == "in_progress",
        item["call_id"]?.stringValue?.isEmpty == false,
        let operation = item["operation"],
        operation["path"]?.stringValue?.isEmpty == false else { return false }
      switch operation["type"]?.stringValue {
      case "create_file", "update_file": return operation["diff"]?.stringValue != nil
      case "delete_file": return operation["diff"] == nil
      default: return false
      }
    }
  }
  public let usage: ResponsesUsage?
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let raw: JSONValue

  fileprivate init(_ value: JSONValue, keys: RequestKeys) throws {
    guard let id = value["id"]?.stringValue, id.hasPrefix("resp_"),
      let model = value["model"]?.stringValue,
      let receipt = generationReceipt(value["aipay"]) else { throw InvalidResponsesReply() }
    self.id = id
    self.model = model
    raw = value
    requestKeys = keys
    aipay = receipt
    receiptOnly = value["type"] == "aipay_receipt"
    if receiptOnly {
      guard receipt.replayed == true, value["aipay"]?["note"]?.stringValue != nil
      else { throw InvalidResponsesReply() }
      status = nil
      output = nil
      usage = nil
    } else {
      guard value["object"] == "response", value["store"] == false,
        let state = value["status"]?.stringValue, state == "completed" || state == "incomplete",
        let items = value["output"]?.arrayValue, let counts = ResponsesUsage(value["usage"])
      else { throw InvalidResponsesReply() }
      output = items
      status = state
      usage = counts
    }
  }
}

/// The raw frame keeps additional response event types and typed output items.
public struct ResponsesEvent: Sendable {
  public let type: String
  public let raw: JSONValue
  /// Present on response.completed, response.incomplete, and JSON replay only.
  public let response: ResponsesResponse?
  public var sequenceNumber: Int? { raw["sequence_number"]?.intValue }
  public var delta: String? { raw["delta"]?.stringValue }
  public var diff: String? { raw["diff"]?.stringValue }
  public var aipay: AIPayReceipt? { response?.aipay }
}

/// Require both the matching settled event and the end marker. A JSON recovery
/// response produces a single replay event, even when stream was requested.
public struct ResponsesStream: AsyncSequence, Sendable {
  public typealias Element = ResponsesEvent
  public let requestKeys: RequestKeys
  fileprivate let candidates: Set<String>
  fileprivate let body: AsyncThrowingStream<Data, any Error>?
  fileprivate let replay: ResponsesResponse?

  public func makeAsyncIterator() -> Iterator { Iterator(self) }

  public struct Iterator: AsyncIteratorProtocol {
    private let keys: RequestKeys
    private let candidates: Set<String>
    private var model: String?
    private var body: AsyncThrowingStream<Data, any Error>.AsyncIterator?
    private var replay: ResponsesResponse?
    private var parser = SSEDataFrameParser()
    private var frames: [String] = []
    private var index = 0
    private var id: String?
    private var terminal: ResponsesEvent?
    private var finished = false

    fileprivate init(_ source: ResponsesStream) {
      keys = source.requestKeys
      candidates = source.candidates
      body = source.body?.makeAsyncIterator()
      replay = source.replay
    }

    public mutating func next() async throws -> ResponsesEvent? {
      if finished { return nil }
      if let value = replay {
        replay = nil
        finished = true
        return ResponsesEvent(type: "replay", raw: value.raw, response: value)
      }
      do {
        while true {
          if let frame = frames.popLast() {
            if frame == "[DONE]" {
              guard let terminal else { throw InvalidResponsesReply() }
              finished = true
              body = nil
              return terminal
            }
            guard let event = JSONValue.parse(Data(frame.utf8)) else { throw InvalidResponsesReply() }
            if event["type"] == "error" || event["type"] == "response.failed"
              || event["error"]?.objectValue != nil {
              throw errorFromEnvelope(status: 200, body: event, requestKeys: keys)
            }
            if let value = try decode(event) { return value }
            continue
          }
          guard var it = body, let chunk = try await it.next() else { throw InvalidResponsesReply() }
          body = it
          frames = try parser.feed(chunk).reversed()
        }
      } catch {
        body = nil
        finished = true
        if let apiError = error as? AIPayApiError { throw apiError }
        if error is CancellationError { throw error }
        throw StreamTruncatedError(
          "Incomplete Responses stream. Keep the original payload and request keys.",
          requestKeys: keys, underlying: error)
      }
    }

    private mutating func decode(_ json: JSONValue) throws -> ResponsesEvent? {
      guard terminal == nil, let name = json["type"]?.stringValue, name.hasPrefix("response."),
        json["sequence_number"]?.intValue == index else { throw InvalidResponsesReply() }
      let reply = json["response"]
      if name == "response.created" {
        guard index == 0, let value = reply?["id"]?.stringValue, value.hasPrefix("resp_"),
          reply?["object"] == "response", let name = reply?["model"]?.stringValue, candidates.contains(name)
        else { throw InvalidResponsesReply() }
        id = value
        model = name
      } else {
        guard let id, let model else { throw InvalidResponsesReply() }
        if name == "response.in_progress" {
          guard reply?["id"]?.stringValue == id, reply?["model"]?.stringValue == model
          else { throw InvalidResponsesReply() }
        } else if name == "response.completed" || name == "response.incomplete" {
          guard let reply else { throw InvalidResponsesReply() }
          let value = try ResponsesResponse(reply, keys: keys)
          guard value.model == model, (value.aipay.model ?? model) == model, value.id == id, let status = value.status,
            name == "response." + status else { throw InvalidResponsesReply() }
          terminal = ResponsesEvent(type: name, raw: json, response: value)
          return nil
        }
      }
      index += 1
      return ResponsesEvent(type: name, raw: json, response: nil)
    }
  }
}

extension AIPayClient {
  public var responses: Responses { Responses(core: core) }

  public struct Responses: Sendable {
    let core: ClientCore

    public func create(_ params: ResponsesParams) async throws -> ResponsesResponse {
      let reply = try await send(params, stream: false)
      guard let response = reply.replay else {
        throw AIPayTransportError(
          phase: .response, underlying: UnexpectedEventStream(), requestKeys: reply.requestKeys)
      }
      return response
    }

    public func stream(_ params: ResponsesParams) async throws -> ResponsesStream {
      try await send(params, stream: true)
    }

    private func send(_ params: ResponsesParams, stream: Bool) async throws -> ResponsesStream {
      let reply = try await core.sendGeneration(
        .responses, body: params.body(stream: stream), model: params.model,
        candidates: params.candidates, stream: stream,
        idempotencyKey: params.idempotencyKey, replayKey: params.replayKey,
        limits: SentOutputLimits(maxTokens: nil, maxCompletionTokens: nil, maxOutputTokens: params.maxOutputTokens)
      ) { try ResponsesResponse($0, keys: $1) }
      switch reply {
      case .events(let body, let keys):
        return ResponsesStream(requestKeys: keys, candidates: params.candidates, body: body, replay: nil)
      case .document(let value):
        return ResponsesStream(requestKeys: value.requestKeys, candidates: params.candidates, body: nil, replay: value)
      }
    }
  }
}
