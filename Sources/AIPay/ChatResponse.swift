import Foundation

/// Token counts of a chat request (OpenAI-compatible `usage`). The amounts charged are in the receipt.
public struct ChatUsage: Sendable, Equatable {
  /// Completion creation time on a receipt event, in Unix seconds.
  public let created: Int?
  public var cachedTokens: Int? { raw["prompt_tokens_details"]?["cached_tokens"]?.intValue }
  public var cacheWriteTokens: Int? { raw["prompt_tokens_details"]?["cache_write_tokens"]?.intValue }
  public var reasoningTokens: Int? { raw["completion_tokens_details"]?["reasoning_tokens"]?.intValue }
  /// Only reported counters are present. Token details may overlap.
  public var inputAudioTokens: Int? { raw["prompt_tokens_details"]?["audio_tokens"]?.intValue }
  public var inputVideoTokens: Int? { raw["prompt_tokens_details"]?["video_tokens"]?.intValue }
  public var cacheWrite12hTokens: Int? { raw["prompt_tokens_details"]?["cache_write_tokens_details"]?["ttl_12h_tokens"]?.intValue }
  public var cacheWrite30mTokens: Int? { raw["prompt_tokens_details"]?["cache_write_tokens_details"]?["ttl_30m_tokens"]?.intValue }
  public var outputAudioTokens: Int? { raw["completion_tokens_details"]?["audio_tokens"]?.intValue }
  public var outputImageTokens: Int? { raw["completion_tokens_details"]?["image_tokens"]?.intValue }
  public var acceptedPredictionTokens: Int? { raw["completion_tokens_details"]?["accepted_prediction_tokens"]?.intValue }
  public var rejectedPredictionTokens: Int? { raw["completion_tokens_details"]?["rejected_prediction_tokens"]?.intValue }
  /// Provider-native web fetches. Search counts can overlap with server calls.
  public var webFetchRequests: Int? { raw["server_tool_use_details"]?["web_fetch_requests"]?.intValue }
  /// Server-orchestrated calls requested by the model.
  public var toolCallsRequested: Int? { raw["server_tool_use_details"]?["tool_calls_requested"]?.intValue }
  /// Server-orchestrated calls that produced a result.
  public var toolCallsExecuted: Int? { raw["server_tool_use_details"]?["tool_calls_executed"]?.intValue }
  public var webSearchRequests: Int? { raw["server_tool_use_details"]?["web_search_requests"]?.intValue }
  public let promptTokens: Int
  public let completionTokens: Int
  public let totalTokens: Int
  public let raw: JSONValue

  init(json: JSONValue?, created: Int? = nil) {
    self.created = created
    let json = json ?? .object([:])
    promptTokens = json["prompt_tokens"]?.intValue ?? 0
    completionTokens = json["completion_tokens"]?.intValue ?? 0
    totalTokens = json["total_tokens"]?.intValue ?? 0
    raw = json
  }
}

/// One token's log probability.
public struct ChatTokenLogprob: Sendable, Equatable {
  public struct Alternative: Sendable, Equatable {
    public let token: String
    public let logprob: Double
    public let bytes: [Int]?
  }

  public let token: String
  public let logprob: Double
  public let bytes: [Int]?
  public let topLogprobs: [Alternative]

  init?(json: JSONValue) {
    guard let token = json["token"]?.stringValue, let logprob = json["logprob"]?.doubleValue else { return nil }
    self.token = token
    self.logprob = logprob
    self.bytes = json["bytes"]?.arrayValue?.compactMap(\.intValue)
    self.topLogprobs = (json["top_logprobs"]?.arrayValue ?? []).compactMap { item in
      guard let token = item["token"]?.stringValue, let logprob = item["logprob"]?.doubleValue else {
        return nil
      }
      return Alternative(token: token, logprob: logprob, bytes: item["bytes"]?.arrayValue?.compactMap(\.intValue))
    }
  }
}

/// `choices[].logprobs` when `logprobs: true` was requested; either list may be nil.
public struct ChatLogprobs: Sendable, Equatable {
  public let content: [ChatTokenLogprob]?
  public let refusal: [ChatTokenLogprob]?

  init?(json: JSONValue?) {
    guard let json, json.objectValue != nil else { return nil }
    content = json["content"]?.arrayValue?.compactMap(ChatTokenLogprob.init(json:))
    refusal = json["refusal"]?.arrayValue?.compactMap(ChatTokenLogprob.init(json:))
  }
}

/// Retry with the same keys within 15 minutes after settlement to recover audio.
/// Replay keeps up to 8 MiB for token billing or 12 MiB for a fixed-price MP3.
public struct ChatAudioReplay: Sendable, Equatable {
  /// Base64 of the whole clip in the requested format.
  public let data: String
  public let transcript: String
}

/// A link supplied by the model. Treat it as untrusted.
public struct ChatCitation: Sendable, Equatable {
  public let url: String
  public let title: String?
  public let content: String?
  public let startIndex: Int?
  public let endIndex: Int?

  init?(json: JSONValue) {
    guard json["type"]?.stringValue == "url_citation", let citation = json["url_citation"],
          let url = citation["url"]?.stringValue else { return nil }
    self.url = url
    title = citation["title"]?.stringValue
    content = citation["content"]?.stringValue
    startIndex = citation["start_index"]?.intValue
    endIndex = citation["end_index"]?.intValue
  }
}

/// The assistant's reply.
///
/// `content` is nil when there is no text (only tool calls, a refusal, reasoning or audio). `reasoning`
/// and `reasoningDetails` appear when the model returned reasoning (no request parameter needed).
public struct ChatResponseMessage: Sendable, Equatable {
  public let role: String
  public let content: String?
  public var annotations: [ChatCitation]? { raw["annotations"]?.arrayValue?.compactMap(ChatCitation.init(json:)) }
  public var fileAnnotations: [FileAnnotation]? {
    let files = raw["annotations"]?.arrayValue?.compactMap(FileAnnotation.init(json:))
    return files?.isEmpty == false ? files : nil
  }
  public let toolCalls: [ChatToolCall]?
  public let refusal: String?
  public let reasoning: String?
  public let reasoningDetails: [ChatReasoningDetail]?
  public let audio: ChatAudioReplay?
  public let images: [ChatOutputImage]?
  public let raw: JSONValue

  init(json: JSONValue?) {
    let json = json ?? .object([:])
    role = json["role"]?.stringValue ?? "assistant"
    content = json["content"]?.stringValue
    toolCalls = json["tool_calls"]?.arrayValue?.compactMap(ChatToolCall.init(json:))
    refusal = json["refusal"]?.stringValue
    reasoning = json["reasoning"]?.stringValue
    reasoningDetails = json["reasoning_details"]?.arrayValue?.map(ChatReasoningDetail.init(raw:))
    images = json["images"]?.arrayValue?.compactMap(ChatOutputImage.init(json:))
    if let data = json["audio"]?["data"]?.stringValue {
      audio = ChatAudioReplay(data: data, transcript: json["audio"]?["transcript"]?.stringValue ?? "")
    } else {
      audio = nil
    }
    raw = json
  }
}

/// A non-streaming chat response, or the one-off JSON a same-key resend of a settled request returns.
/// `aipay` is the receipt: response in hand means the charge is booked.
public struct ChatCompletion: Sendable, Equatable {
  public struct Choice: Sendable, Equatable {
    public let index: Int
    public let message: ChatResponseMessage
    /// Present only when `logprobs: true` was requested.
    public let logprobs: ChatLogprobs?
    public let finishReason: String?
  }

  public let id: String
  public let object: String
  public var created: Int? { raw["created"]?.intValue }
  public var serviceTier: String? { raw["service_tier"]?.stringValue }
  public let model: String
  /// Empty on a receipt-only replay (a resend without the Replay-Key).
  public let choices: [Choice]
  public let usage: ChatUsage
  public let aipay: AIPayReceipt
  public let raw: JSONValue

  struct MissingReceipt: Error, CustomStringConvertible {
    var description: String { "chat response has no aipay receipt" }
  }

  init(json: JSONValue) throws {
    guard let receipt = json["aipay"], receipt.objectValue != nil else { throw MissingReceipt() }
    id = json["id"]?.stringValue ?? ""
    object = json["object"]?.stringValue ?? ""
    model = json["model"]?.stringValue ?? ""
    choices = (json["choices"]?.arrayValue ?? []).enumerated().map { offset, choice in
      Choice(
        index: choice["index"]?.intValue ?? offset, message: ChatResponseMessage(json: choice["message"]),
        logprobs: ChatLogprobs(json: choice["logprobs"]), finishReason: choice["finish_reason"]?.stringValue)
    }
    usage = ChatUsage(json: json["usage"], created: json["created"]?.intValue)
    aipay = AIPayReceipt(json: receipt)
    raw = json
  }
}

/// A streamed audio fragment: `data` is a base64 piece of the requested format (decode and append the
/// bytes in order), `transcript` a piece of the spoken text. Either may be absent.
public struct ChatAudioDelta: Sendable, Equatable {
  public let data: String?
  public let transcript: String?
}

/// One streamed tool-call fragment: the first fragment of an `index` carries `id`, `type` and the
/// function name; later ones only what is new (append `arguments` in order).
public struct ChatToolCallDelta: Sendable, Equatable {
  public let index: Int
  public let id: String?
  public let type: String?
  public let functionName: String?
  public let arguments: String?

  init(json: JSONValue, position: Int) {
    index = json["index"]?.intValue ?? position
    id = json["id"]?.stringValue
    type = json["type"]?.stringValue
    functionName = json["function"]?["name"]?.stringValue
    arguments = json["function"]?["arguments"]?.stringValue
  }
}

/// One `chat.completion.chunk` frame of a stream, as received.
public struct ChatChunk: Sendable, Equatable {
  /// File results in the first choice of an annotations frame.
  public var fileAnnotations: [FileAnnotation] {
    raw["choices"]?.arrayValue?.first?["delta"]?["annotations"]?.arrayValue?.compactMap(FileAnnotation.init(json:)) ?? []
  }

  public struct Delta: Sendable, Equatable {
    public let role: String?
    public let content: String?
    public let audio: ChatAudioDelta?
    public let images: [ChatOutputImage]?
    public let annotations: [ChatCitation]?
    public let toolCalls: [ChatToolCallDelta]?
    public let refusal: String?
    public let reasoning: String?
    public let reasoningDetails: [ChatReasoningDetail]?
  }

  public struct Choice: Sendable, Equatable {
    public let index: Int
    public let delta: Delta
    /// Present on every frame when `logprobs: true` was requested (nil when the frame has none).
    public let logprobs: ChatLogprobs?
    public let finishReason: String?
  }

  public let id: String
  public let object: String
  public var created: Int? { raw["created"]?.intValue }
  public var serviceTier: String? { raw["service_tier"]?.stringValue }
  public let model: String
  public let choices: [Choice]
  public let raw: JSONValue

  init(json: JSONValue) {
    id = json["id"]?.stringValue ?? ""
    object = json["object"]?.stringValue ?? ""
    model = json["model"]?.stringValue ?? ""
    choices = (json["choices"]?.arrayValue ?? []).enumerated().map { offset, choice in
      let delta = choice["delta"] ?? .object([:])
      var audio: ChatAudioDelta?
      if let audioJSON = delta["audio"], audioJSON.objectValue != nil {
        let data = audioJSON["data"]?.stringValue
        let transcript = audioJSON["transcript"]?.stringValue
        if data != nil || transcript != nil { audio = ChatAudioDelta(data: data, transcript: transcript) }
      }
      return Choice(
        index: choice["index"]?.intValue ?? offset,
        delta: Delta(
          role: delta["role"]?.stringValue,
          content: delta["content"]?.stringValue,
          audio: audio,
        images: delta["images"]?.arrayValue?.compactMap(ChatOutputImage.init(json:)),
          annotations: delta["annotations"]?.arrayValue?.compactMap(ChatCitation.init(json:)),
          toolCalls: delta["tool_calls"]?.arrayValue?.enumerated().map {
            ChatToolCallDelta(json: $0.element, position: $0.offset)
          },
          refusal: delta["refusal"]?.stringValue,
          reasoning: delta["reasoning"]?.stringValue,
          reasoningDetails: delta["reasoning_details"]?.arrayValue?.map(ChatReasoningDetail.init(raw:))),
        logprobs: ChatLogprobs(json: choice["logprobs"]),
        finishReason: choice["finish_reason"]?.stringValue)
    }
    raw = json
  }
}

/// Stream events, in frame order. One frame can yield several, in this order: reasoning, audio, images,
/// toolCalls, refusal, delta, logprobs.
///
/// - `receipt`: the charge is booked (receipt frame in hand = settlement committed); carries the final
///   `finishReason`. A stream that ends without it throws `StreamTruncatedError`.
/// - `replay`: resending an already-settled streaming request with the same key returns one-off JSON
///   (not SSE): the receipt, or the original content when the Replay-Key was sent.
public enum ChatStreamEvent: Sendable, Equatable {
  case delta(String, chunk: ChatChunk)
  case audio(ChatAudioDelta, chunk: ChatChunk)
  case images([ChatOutputImage], chunk: ChatChunk)
  /// The array contains URL citations. Read chunk.fileAnnotations for PDF results.
  case annotations([ChatCitation], chunk: ChatChunk)
  case toolCalls([ChatToolCallDelta], chunk: ChatChunk)
  case refusal(String, chunk: ChatChunk)
  case reasoning(String?, details: [ChatReasoningDetail]?, chunk: ChatChunk)
  case logprobs(ChatLogprobs, chunk: ChatChunk)
  case receipt(usage: ChatUsage, aipay: AIPayReceipt, finishReason: String?)
  case replay(ChatCompletion)
}
