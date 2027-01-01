import Foundation

public struct MessagesFallback: Sendable, Equatable {
  public var model: String

  public init(model: String) { self.model = model }

  fileprivate var value: JSONValue { .object(["model": .string(model)]) }
}

/// Request client proposals with MessagesParams.tools. Treat every tool_use as
/// untrusted input. Neither AI Pay nor this SDK executes commands or opens files.
public enum MessagesClientTools {
  /// Use nil or a value in ModelCapabilities.messagesBashEngines.
  public static func bash(engine: String? = nil) -> JSONValue {
    var value: [String: JSONValue] = ["type": "bash"]
    if let engine { value["parameters"] = .object(["engine": .string(engine)]) }
    return .object(value)
  }

  public static func bash20250124() -> JSONValue {
    .object(["type": "bash_20250124", "name": "bash"])
  }

  public static func textEditor() -> JSONValue {
    .object(["type": "text_editor_20250124", "name": "str_replace_editor"])
  }

  /// After a complete message, reply separately to each declined tool_use.
  public static func decline(toolUseId: String) -> JSONValue {
    .object(["type": "tool_result", "tool_use_id": .string(toolUseId),
             "is_error": true, "content": "Declined by the application."])
  }
}

/// Native search tools for Messages. Check ModelCapabilities.messagesWebSearchTypes first.
public enum MessagesWebSearch: String, Sendable, CaseIterable {
  case v20250305 = "web_search_20250305"
  case v20260209 = "web_search_20260209"
  case v20260318 = "web_search_20260318"

  /// Pass one domain list at most. The service applies the model's limit to maxUses.
  public func tool(maxUses: Int? = nil, allowedDomains: [String]? = nil,
                   blockedDomains: [String]? = nil) -> JSONValue {
    tool(maxUses: maxUses, allowedDomains: allowedDomains, blockedDomains: blockedDomains, userLocation: nil)
  }

  public func tool(maxUses: Int? = nil, allowedDomains: [String]? = nil,
                   blockedDomains: [String]? = nil, userLocation: WebSearchLocation?) -> JSONValue {
    var value: [String: JSONValue] = ["type": .string(rawValue), "name": "web_search"]
    value["user_location"] = userLocation?.json
    value["max_uses"] = maxUses.map { .number(Double($0)) }
    value["allowed_domains"] = allowedDomains.map { .array($0.map(JSONValue.string)) }
    value["blocked_domains"] = blockedDomains.map { .array($0.map(JSONValue.string)) }
    return .object(value)
  }
}

/// Anthropic Messages. Pass back the complete JSON blocks, including empty signatures, empty inputs and redacted thinking.
public struct MessagesParams: Sendable {
  /// An explicit primary takes precedence over the ordered list.
  private var primary: String?
  public var model: String {
    get { primary ?? models?.first ?? "" }
    set { primary = newValue }
  }
  public var models: [String]?
  public var route: String?
  /// Use only with a primary model, in place of models.
  public var fallbacks: [MessagesFallback]?
  public var messages: [JSONValue]
  public var maxTokens: Int
  public var system: JSONValue?
  public var cacheControl: JSONValue?
  public var thinking: JSONValue?
  public var tools: [JSONValue]?
  public var toolChoice: JSONValue?
  /// Any matching condition can end the loop.
  public var stopServerToolsWhen: [ServerToolStop]?
  public var plugins: [TextPlugin]?
  /// Use instead of a search tool. Search billing and limits still apply.
  public var webPlugin: WebSearchPlugin?
  public var transforms: [TextTransform]?
  public var temperature: Double?
  public var topP: Double?
  public var topK: Int?
  public var stopSequences: [String]?
  public var outputConfig: JSONValue?
  public var metadata: JSONValue?
  /// Check messagesContextEdits. Put thinking first when sending both edits. The provider receives the full history.
  public var contextManagement: JSONValue?
  /// Local compatibility data, excluded from provider requests.
  public var trace: JSONValue?
  /// Up to 256 characters. Does not replace the platform's end user identifier.
  public var user: String?
  public var sessionId: String?
  public var continuationReceipt: String?
  public var provider: ProviderPrivacy?
  /// Reject unsupported cache settings before a hold.
  public var requireParameters: Bool?
  /// Select the separately priced :tee variant alongside any provider restrictions.
  public var tee: Bool = false
  public var idempotencyKey: String?
  public var replayKey: String?
  /// Request "priority" only where ModelInfo.priority lists the eligible price.
  public var serviceTier: String? = nil
  /// Optional "fast" alias for priority. Omit both preferences to keep standard pricing.
  public var speed: String? = nil

  /// Uses the first name as primary without adding a separate model field.
  public init(models: [String], messages: [JSONValue], maxTokens: Int) {
    self.models = models
    self.messages = messages
    self.maxTokens = maxTokens
  }

  public init(model: String, messages: [JSONValue], maxTokens: Int) {
    self.primary = model
    self.messages = messages
    self.maxTokens = maxTokens
  }

  fileprivate var candidates: Set<String> {
    let names = (models ?? []) + (fallbacks ?? []).map { $0.model }
    return inferenceCandidates(primary, choices: names, tee: tee)
  }

  func body(stream: Bool) throws -> Data {
    var body: [String: JSONValue] = [
      "messages": .array(messages),
      "max_tokens": .number(Double(maxTokens)), "stream": .bool(stream),
    ]
    body["model"] = primary.map(JSONValue.string)
    body["models"] = models.map { .array($0.map(JSONValue.string)) }
    body["route"] = route.map(JSONValue.string)
    body["fallbacks"] = fallbacks.map { .array($0.map { $0.value }) }
    body["system"] = system
    body["cache_control"] = cacheControl
    body["thinking"] = thinking
    body["tools"] = tools.map(JSONValue.array)
    body["tool_choice"] = toolChoice
    body["stop_server_tools_when"] = stopServerToolsWhen.map(ServerToolStop.list)
    let web = try webPlugin.map { try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode([$0])) }
    body["plugins"] = try mergedTextPlugins(web, plugins)
    body["transforms"] = transforms.map { .array($0.map { .string($0.rawValue) }) }
    body["temperature"] = temperature.map(JSONValue.number)
    body["top_p"] = topP.map(JSONValue.number)
    body["top_k"] = topK.map { .number(Double($0)) }
    body["stop_sequences"] = stopSequences.map { .array($0.map(JSONValue.string)) }
    body["output_config"] = outputConfig
    body["metadata"] = metadata
    body["context_management"] = contextManagement
    body["trace"] = trace
    body["user"] = user.map(JSONValue.string)
    body["session_id"] = sessionId.map(JSONValue.string)
    body["continuation_receipt"] = continuationReceipt.map(JSONValue.string)
    body["service_tier"] = serviceTier.map(JSONValue.string)
    body["speed"] = speed.map(JSONValue.string)
    body["provider"] = inferenceProvider(provider, tee: tee, requireParameters: requireParameters)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

public struct MessagesUsage: Sendable, Equatable {
  public var deferredToolsDetails: DeferredToolsDetails? { DeferredToolsDetails(raw["deferred_tools_details"]) }
  public var serviceTier: String? { raw["service_tier"]?.stringValue }
  public var speed: String? { raw["speed"]?.stringValue }
  /// Input excludes cache hits and writes. Output includes thinking.
  public let inputTokens: Int
  public let outputTokens: Int
  public let cacheCreationInputTokens: Int
  /// These quantities partition cacheCreationInputTokens. Do not add the total again.
  public var cacheCreation5mInputTokens: Int? { raw["cache_creation"]?["ephemeral_5m_input_tokens"]?.intValue }
  public var cacheCreation1hInputTokens: Int? { raw["cache_creation"]?["ephemeral_1h_input_tokens"]?.intValue }
  public let cacheReadInputTokens: Int
  /// Native and Exa may both report this count. Read aipay.usage.web_search for the billed count.
  public var webSearchRequests: Int? { raw["server_tool_use"]?["web_search_requests"]?.intValue }
  public var toolCallsExecuted: Int? { raw["server_tool_use"]?["tool_calls_executed"]?.intValue }
  public let raw: JSONValue

  fileprivate init?(_ value: JSONValue?) {
    guard let value, let input = value["input_tokens"]?.intValue, input >= 0,
      let output = value["output_tokens"]?.intValue, output >= 0,
      let write = value["cache_creation_input_tokens"]?.intValue, write >= 0,
      let read = value["cache_read_input_tokens"]?.intValue, read >= 0
    else { return nil }
    inputTokens = input
    outputTokens = output
    cacheCreationInputTokens = write
    cacheReadInputTokens = read
    raw = value
  }
}

private struct InvalidMessagesResponse: Error {}

public struct MessagesResponse: Sendable {
  public let id: String
  public let model: String
  public let receiptOnly: Bool
  public let content: [JSONValue]?
  public let stopReason: String?
  /// Provider-reported counters. An empty array means no edit was applied.
  public var appliedEdits: [JSONValue]? {
    receiptOnly ? nil : raw["context_management"]?["applied_edits"]?.arrayValue
  }
  public let usage: MessagesUsage?
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let raw: JSONValue

  fileprivate init(_ value: JSONValue, keys: RequestKeys) throws {
    guard let id = value["id"]?.stringValue, let model = value["model"]?.stringValue,
      let receipt = generationReceipt(value["aipay"]) else { throw InvalidMessagesResponse() }
    self.id = id
    self.model = model
    raw = value
    requestKeys = keys
    aipay = receipt
    receiptOnly = value["type"] == "aipay_receipt"
    if receiptOnly {
      guard value["aipay"]?["replayed"] == true, value["aipay"]?["note"]?.stringValue != nil
      else { throw InvalidMessagesResponse() }
      content = nil
      stopReason = nil
      usage = nil
    } else {
      guard value["type"] == "message", value["role"] == "assistant",
        let blocks = value["content"]?.arrayValue,
        let reason = value["stop_reason"]?.stringValue, let counts = MessagesUsage(value["usage"])
      else { throw InvalidMessagesResponse() }
      content = blocks
      stopReason = reason
      usage = counts
    }
  }
}

public struct MessagesEvent: Sendable {
  public enum Kind: String, Sendable {
    case messageStart = "message_start"
    case contentBlockStart = "content_block_start"
    case contentBlockDelta = "content_block_delta"
    case contentBlockStop = "content_block_stop"
    case messageDelta = "message_delta"
    case messageStop = "message_stop"
    case replay
  }

  public let type: Kind
  public let raw: JSONValue
  public let replay: MessagesResponse?
  public var appliedEdits: [JSONValue]? {
    type == .messageDelta ? raw["context_management"]?["applied_edits"]?.arrayValue : replay?.appliedEdits
  }
  public var index: Int? { raw["index"]?.intValue }
  public var delta: JSONValue? { raw["delta"] }
  public var contentBlock: JSONValue? { raw["content_block"] }
  public var aipay: AIPayReceipt? {
    type == .messageDelta ? generationReceipt(raw["aipay"]) : replay?.aipay
  }
  public var usage: MessagesUsage? {
    if type == .messageStart { return MessagesUsage(raw["message"]?["usage"]) }
    return type == .messageDelta ? MessagesUsage(raw["usage"]) : replay?.usage
  }
}

/// A single-use stream. Require messageStop after the priced messageDelta.
/// A same-key JSON response emits exactly one replay event.
public struct MessagesStream: AsyncSequence, Sendable {
  public typealias Element = MessagesEvent
  public let requestKeys: RequestKeys
  fileprivate let candidates: Set<String>
  fileprivate let body: AsyncThrowingStream<Data, any Error>?
  fileprivate let replay: MessagesResponse?

  public func makeAsyncIterator() -> Iterator { Iterator(self) }

  public struct Iterator: AsyncIteratorProtocol {
    private let keys: RequestKeys
    private let candidates: Set<String>
    private var selected: String?
    private var body: AsyncThrowingStream<Data, any Error>.AsyncIterator?
    private var replay: MessagesResponse?
    private var parser = SSEDataFrameParser()
    private var frames: [String] = []
    private var index = 0
    private var started = false
    private var active = false
    private var priced = false
    private var finished = false

    fileprivate init(_ source: MessagesStream) {
      keys = source.requestKeys
      candidates = source.candidates
      body = source.body?.makeAsyncIterator()
      replay = source.replay
    }

    public mutating func next() async throws -> MessagesEvent? {
      if finished { return nil }
      if let message = replay {
        replay = nil
        finished = true
        return MessagesEvent(type: .replay, raw: message.raw, replay: message)
      }
      do {
        while true {
          if let frame = frames.popLast() {
            guard let event = JSONValue.parse(Data(frame.utf8)) else { throw InvalidMessagesResponse() }
            if event["type"] == "error" || event["error"] != nil {
              throw errorFromEnvelope(status: 200, body: event, requestKeys: keys)
            }
            guard let name = event["type"]?.stringValue, !name.isEmpty else { throw InvalidMessagesResponse() }
            if MessagesEvent.Kind(rawValue: name) == nil { continue }
            return try decode(event)
          }
          guard var it = body, let chunk = try await it.next() else { throw InvalidMessagesResponse() }
          body = it
          frames = try parser.feed(chunk).reversed()
        }
      } catch {
        body = nil
        finished = true
        if let apiError = error as? AIPayApiError { throw apiError }
        throw StreamTruncatedError(
          "Incomplete Messages stream. Keep the original payload and request keys.",
          requestKeys: keys, underlying: error)
      }
    }

    private mutating func decode(_ json: JSONValue) throws -> MessagesEvent {
      guard let name = json["type"]?.stringValue, let kind = MessagesEvent.Kind(rawValue: name)
      else { throw InvalidMessagesResponse() }
      let event = MessagesEvent(type: kind, raw: json, replay: nil)
      switch kind {
      case .messageStart:
        guard !started, json["message"]?["type"] == "message", event.usage != nil,
          let name = json["message"]?["model"]?.stringValue ?? (candidates.count == 1 ? candidates.first : nil),
          candidates.contains(name)
        else { throw InvalidMessagesResponse() }
        selected = name
        started = true
      case .messageStop:
        guard priced else { throw InvalidMessagesResponse() }
        body = nil
        finished = true
      case .messageDelta:
        guard started, !active, !priced, event.aipay != nil, event.usage != nil,
          (event.aipay?.model ?? selected) == selected,
          event.delta?["stop_reason"]?.stringValue != nil else { throw InvalidMessagesResponse() }
        priced = true
      case .contentBlockStart, .contentBlockDelta, .contentBlockStop:
        guard started, !priced, event.index == index else { throw InvalidMessagesResponse() }
        if kind == .contentBlockStart {
          guard !active, event.contentBlock?.objectValue != nil else { throw InvalidMessagesResponse() }
          active = true
        } else if kind == .contentBlockDelta {
          guard active, event.delta?.objectValue != nil else { throw InvalidMessagesResponse() }
        } else {
          guard active else { throw InvalidMessagesResponse() }
          index += 1
          active = false
        }
      case .replay:
        throw InvalidMessagesResponse()
      }
      return event
    }
  }
}

extension AIPayClient {
  public var messages: Messages { Messages(core: core) }

  public struct Messages: Sendable {
    let core: ClientCore

    public func create(_ params: MessagesParams) async throws -> MessagesResponse {
      let result = try await send(params, stream: false)
      guard let message = result.replay else {
        throw AIPayTransportError(
          phase: .response, underlying: UnexpectedEventStream(), requestKeys: result.requestKeys)
      }
      return message
    }

    public func stream(_ params: MessagesParams) async throws -> MessagesStream {
      try await send(params, stream: true)
    }

    private func send(_ params: MessagesParams, stream: Bool) async throws -> MessagesStream {
      let reply = try await core.sendGeneration(
        .messages, body: params.body(stream: stream), model: params.model,
        candidates: params.candidates, stream: stream,
        idempotencyKey: params.idempotencyKey, replayKey: params.replayKey,
        limits: SentOutputLimits(maxTokens: params.maxTokens, maxCompletionTokens: nil)
      ) { try MessagesResponse($0, keys: $1) }
      switch reply {
      case .events(let body, let keys):
        return MessagesStream(requestKeys: keys, candidates: params.candidates, body: body, replay: nil)
      case .document(let value):
        return MessagesStream(requestKeys: value.requestKeys, candidates: params.candidates, body: nil, replay: value)
      }
    }
  }
}
