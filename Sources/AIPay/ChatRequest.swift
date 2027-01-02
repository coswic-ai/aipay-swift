import Foundation

/// Who wrote a message.
public enum ChatRole: String, Sendable, Codable, Equatable {
  case system
  case developer
  case user
  case assistant
  case tool
}

/// A value from an open set (formats, details): the known ones are static members, and any other
/// string the server starts accepting can still be sent.
public struct ChatOpenValue: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
  /// Only for models with originalImageLimits. May use more input tokens than high.
  public static let original = ChatOpenValue(rawValue: "original")
  public let rawValue: String
  public init(rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { self.rawValue = value }
  public init(from decoder: any Decoder) throws {
    rawValue = try decoder.singleValueContainer().decode(String.self)
  }
  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

/// Enable automatic breakpoints where the model lists automaticCacheControlTTLs.
public struct CacheControl: Encodable, Sendable, Equatable {
  public let type = "ephemeral"
  public var ttl: ChatOpenValue?
  public init(ttl: ChatOpenValue? = nil) { self.ttl = ttl }
}

/// Use explicit mode with no markers to disable automatic writes on supported routes.
public struct PromptCacheOptions: Encodable, Sendable, Equatable {
  public var mode: ChatOpenValue?
  public var ttl: ChatOpenValue?
  public init(mode: ChatOpenValue? = nil, ttl: ChatOpenValue? = nil) {
    self.mode = mode
    self.ttl = ttl
  }
}

/// One part of a multi-part user message.
///
/// Which models accept images, audio and PDF comes from `models.list()` (`aipay.capabilities`,
/// `audio_input`, `pdf_input`, `native_pdf_input`); a model that cannot take a part refuses it with 400 before
/// anything is charged.
public enum ChatContentPart: Sendable, Equatable {
  /// Put one ephemeral cache breakpoint on a part. Use a published cacheControlTTLs value (default 5m).
  indirect case cached(ChatContentPart, ttl: ChatOpenValue? = nil)
  /// Mark this text as the end of the shared prefix. Omit ttl for a converted breakpoint.
  case promptCacheBreakpoint(String, ttl: ChatOpenValue? = nil)
  case text(String)
  /// Image data URL, or a public HTTPS link on a route listing image in httpsInput.
  case imageURL(String, detail: ChatOpenValue? = nil)
  /// Base64 without a data URL prefix. Check audioInputFormats and maximumAudioClips.
  case inputAudio(data: String, format: ChatOpenValue)
  /// Legacy Chat video type. Uses the same nested video_url object and limits as videoClip.
  case inputVideo(
    url: String, startOffset: String? = nil, endOffset: String? = nil,
    fps: Double? = nil, processing: ChatOpenValue? = nil
  )
  /// Check videoInputFormats for uploads, httpsInput for direct links, youtubeInput for public watch URLs.
  case videoURL(String)
  /// Use absolute offsets like "5.5s". Only static sampling accepts offsets or fps.
  case videoClip(
    url: String, startOffset: String? = nil, endOffset: String? = nil,
    fps: Double? = nil, processing: ChatOpenValue? = nil
  )
  /// A PDF data URL or, where httpsInput.pdfEngines permits, a public HTTPS link.
  case file(fileData: String, filename: String? = nil)
  /// A PDF uploaded under the same authorization. Check ModelInfo.fileIdInput.
  case storedFile(fileId: String)
}

extension ChatContentPart: Encodable {
  private enum Keys: String, CodingKey {
    case type, text, url, detail, data, format, filename, ttl
    case cacheControl = "cache_control"
    case mode
    case promptCacheBreakpoint = "prompt_cache_breakpoint"
    case imageURL = "image_url"
    case videoURL = "video_url"
    case startOffset = "start_offset"
    case endOffset = "end_offset"
    case fps, processing
    case inputAudio = "input_audio"
    case file
    case fileData = "file_data"
    case fileId = "file_id"
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: Keys.self)
    switch self {
    case .cached(let part, let ttl):
      switch part {
      case .cached, .promptCacheBreakpoint:
        throw EncodingError.invalidValue("cache_control", .init(
          codingPath: encoder.codingPath, debugDescription: "Only one cache breakpoint per content part"))
      default: break
      }
      try part.encode(to: encoder)
      var control = container.nestedContainer(keyedBy: Keys.self, forKey: .cacheControl)
      try control.encode("ephemeral", forKey: .type)
      try control.encodeIfPresent(ttl, forKey: .ttl)
    case .promptCacheBreakpoint(let value, let ttl):
      try ChatContentPart.text(value).encode(to: encoder)
      var marker = container.nestedContainer(keyedBy: Keys.self, forKey: .promptCacheBreakpoint)
      try marker.encode("explicit", forKey: .mode)
      try marker.encodeIfPresent(ttl, forKey: .ttl)
    case .text(let text):
      try container.encode("text", forKey: .type)
      try container.encode(text, forKey: .text)
    case .imageURL(let url, let detail):
      try container.encode("image_url", forKey: .type)
      var image = container.nestedContainer(keyedBy: Keys.self, forKey: .imageURL)
      try image.encode(url, forKey: .url)
      try image.encodeIfPresent(detail, forKey: .detail)
    case .videoURL(let url):
      try container.encode("video_url", forKey: .type)
      var video = container.nestedContainer(keyedBy: Keys.self, forKey: .videoURL)
      try video.encode(url, forKey: .url)
    case .videoClip(let url, let start, let end, let fps, let processing),
         .inputVideo(let url, let start, let end, let fps, let processing):
      if case .inputVideo = self {
        try container.encode("input_video", forKey: .type)
      } else {
        try container.encode("video_url", forKey: .type)
      }
      var video = container.nestedContainer(keyedBy: Keys.self, forKey: .videoURL)
      try video.encode(url, forKey: .url)
      try video.encodeIfPresent(start, forKey: .startOffset)
      try video.encodeIfPresent(end, forKey: .endOffset)
      try video.encodeIfPresent(fps, forKey: .fps)
      try video.encodeIfPresent(processing, forKey: .processing)
    case .inputAudio(let data, let format):
      try container.encode("input_audio", forKey: .type)
      var audio = container.nestedContainer(keyedBy: Keys.self, forKey: .inputAudio)
      try audio.encode(data, forKey: .data)
      try audio.encode(format, forKey: .format)
    case .storedFile(let id):
      guard validStoredFileId(id) else { throw MediaError.invalidInput }
      try container.encode("file", forKey: .type)
      var file = container.nestedContainer(keyedBy: Keys.self, forKey: .file)
      try file.encode(id, forKey: .fileId)
    case .file(let fileData, let filename):
      try container.encode("file", forKey: .type)
      var file = container.nestedContainer(keyedBy: Keys.self, forKey: .file)
      try file.encodeIfPresent(filename, forKey: .filename)
      try file.encode(fileData, forKey: .fileData)
    }
  }
}

/// A function the model may call (only `type: "function"`; 1–128 per request, unique names).
public struct ChatTool: Sendable, Equatable, Encodable {
  public struct Function: Sendable, Equatable, Encodable {
    /// 1–64 letters, digits, `_` or `-`.
    public var name: String
    public var description: String?
    /// JSON Schema of the arguments.
    public var parameters: JSONValue?
    public var strict: Bool?
    /// Leave find_tools or a similar client search function visible.
    public var deferLoading: Bool?

    private enum CodingKeys: String, CodingKey {
      case name, description, parameters, strict
      case deferLoading = "defer_loading"
    }

    public init(name: String, description: String? = nil, parameters: JSONValue? = nil, strict: Bool? = nil) {
      self.name = name
      self.description = description
      self.parameters = parameters
      self.strict = strict
    }
  }

  public var type: String
  public var function: Function
  /// Alias of function.deferLoading. Omit it when using the function field.
  public var deferLoading: Bool?

  private enum CodingKeys: String, CodingKey {
    case type, function
    case deferLoading = "defer_loading"
  }

  public init(function: Function) {
    self.type = "function"
    self.function = function
  }

  public static func function(
    name: String, description: String? = nil, parameters: JSONValue? = nil, strict: Bool? = nil,
    deferLoading: Bool
  ) -> ChatTool {
    var tool = function(name: name, description: description, parameters: parameters, strict: strict)
    tool.function.deferLoading = deferLoading
    return tool
  }

  public static func function(
    name: String, description: String? = nil, parameters: JSONValue? = nil, strict: Bool? = nil
  ) -> ChatTool {
    ChatTool(function: Function(name: name, description: description, parameters: parameters, strict: strict))
  }
}

/// A complete tool call (non-streaming reply, or the call you send back in the assistant history).
public struct ChatToolCall: Sendable, Equatable, Codable {
  public struct Function: Sendable, Equatable, Codable {
    public var name: String
    /// The arguments as the model wrote them: a JSON text your app parses and validates.
    public var arguments: String
    public init(name: String, arguments: String) {
      self.name = name
      self.arguments = arguments
    }
  }

  public var id: String
  public var type: String
  public var function: Function

  public init(id: String, type: String = "function", function: Function) {
    self.id = id
    self.type = type
    self.function = function
  }

  init?(json: JSONValue) {
    guard let id = json["id"]?.stringValue, let name = json["function"]?["name"]?.stringValue else {
      return nil
    }
    self.id = id
    self.type = json["type"]?.stringValue ?? "function"
    self.function = Function(name: name, arguments: json["function"]?["arguments"]?.stringValue ?? "")
  }
}

/// Which tools the model may use.
public enum ChatToolChoice: Sendable, Equatable, Encodable {
  case none
  case auto
  case required
  case function(name: String)

  public func encode(to encoder: any Encoder) throws {
    switch self {
    case .none: var c = encoder.singleValueContainer(); try c.encode("none")
    case .auto: var c = encoder.singleValueContainer(); try c.encode("auto")
    case .required: var c = encoder.singleValueContainer(); try c.encode("required")
    case .function(let name):
      let value: JSONValue = ["type": "function", "function": ["name": .string(name)]]
      try value.encode(to: encoder)
    }
  }
}

/// `jsonObject`, `grammar` and `python` require `response_format`. `jsonSchema` requires
/// `structured_outputs`. The provider controls the format. Validate returned text before use.
public enum ChatResponseFormat: Sendable, Equatable, Encodable {
  case text
  case jsonObject
  /// The grammar is forwarded verbatim to the provider.
  case grammar(String)
  /// Request Python source as text. The SDK does not run it.
  case python
  case jsonSchema(name: String, description: String? = nil, schema: JSONValue? = nil, strict: Bool? = nil)

  public func encode(to encoder: any Encoder) throws {
    let value: JSONValue
    switch self {
    case .text: value = ["type": "text"]
    case .jsonObject: value = ["type": "json_object"]
    case .grammar(let rule): value = ["type": "grammar", "grammar": .string(rule)]
    case .python: value = ["type": "python"]
    case .jsonSchema(let name, let description, let schema, let strict):
      var definition: [String: JSONValue] = ["name": .string(name)]
      if let description { definition["description"] = .string(description) }
      if let schema { definition["schema"] = schema }
      if let strict { definition["strict"] = .bool(strict) }
      value = ["type": "json_schema", "json_schema": .object(definition)]
    }
    try value.encode(to: encoder)
  }
}

/// `stop`: one string or several.
public enum ChatStop: Sendable, Equatable, Encodable, ExpressibleByStringLiteral, ExpressibleByArrayLiteral {
  case single(String)
  case multiple([String])

  public init(stringLiteral value: String) { self = .single(value) }
  public init(arrayLiteral elements: String...) { self = .multiple(elements) }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .single(let value): try container.encode(value)
    case .multiple(let values): try container.encode(values)
    }
  }
}

/// A complete image data URL from a chat completion or streaming delta.
/// Keep its position and pass it back as assistant history when editing.
public struct ChatOutputImage: Sendable, Equatable, Encodable, CustomStringConvertible {
  public let url: String
  public let index: Int?

  public init(url: String, index: Int? = nil) {
    self.url = url
    self.index = index
  }

  init?(json: JSONValue) {
    guard let url = json["image_url"]?["url"]?.stringValue else { return nil }
    self.init(url: url, index: json["index"]?.intValue)
  }

  public var description: String { "ChatOutputImage(\(url.utf8.count) URL bytes)" }

  private enum Keys: String, CodingKey {
    case type, index, url
    case imageURL = "image_url"
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Keys.self)
    try c.encode("image_url", forKey: .type)
    try c.encodeIfPresent(index, forKey: .index)
    var link = c.nestedContainer(keyedBy: Keys.self, forKey: .imageURL)
    try link.encode(url, forKey: .url)
  }
}

/// Output options for chat. Check the model's chatImageOutput before sending.
public struct ChatImageConfig: Sendable, Equatable, Encodable {
  public var aspectRatio: String?
  public var imageSize: String?
  public var quality: String?
  public var background: String?
  public var outputFormat: String?
  /// 0 through 100 for JPEG and WebP.
  public var outputCompression: Int?

  public init(
    aspectRatio: String? = nil, imageSize: String? = nil, quality: String? = nil,
    background: String? = nil, outputFormat: String? = nil, outputCompression: Int? = nil
  ) {
    self.aspectRatio = aspectRatio
    self.imageSize = imageSize
    self.quality = quality
    self.background = background
    self.outputFormat = outputFormat
    self.outputCompression = outputCompression
  }

  private enum CodingKeys: String, CodingKey {
    case aspectRatio = "aspect_ratio"
    case imageSize = "image_size"
    case quality, background
    case outputFormat = "output_format"
    case outputCompression = "output_compression"
  }
}

/// Voice-based streaming output. Omit this object when audioOutput.voiceRequired is false.
public struct ChatAudioOutputParams: Sendable, Equatable, Encodable {
  /// A voice name of 1–64 letters, digits, `_` or `-` (for example `alloy`).
  public var voice: String
  /// `wav`, `aac`, `mp3`, `flac`, `opus` or `pcm16`, per the model's published capabilities.
  public var format: ChatOpenValue

  public init(voice: String, format: ChatOpenValue) {
    self.voice = voice
    self.format = format
  }
}

/// Reasoning items the model returned (`message.reasoning_details`). Kept as the exact JSON so you can
/// send them back unchanged in the assistant history.
public struct ChatReasoningDetail: Sendable, Equatable, Codable {
  public let raw: JSONValue

  public init(raw: JSONValue) { self.raw = raw }
  public init(from decoder: any Decoder) throws { raw = try JSONValue(from: decoder) }
  public func encode(to encoder: any Encoder) throws { try raw.encode(to: encoder) }

  /// `reasoning.text`, `reasoning.summary` or `reasoning.encrypted`.
  public var type: String? { raw["type"]?.stringValue }
  public var text: String? { raw["text"]?.stringValue }
  public var summary: String? { raw["summary"]?.stringValue }
}

/// A conversation message.
///
/// `assistant` history may carry `toolCalls` (with `content` null or omitted) and the reasoning the
/// model returned; only those assistant messages may omit `content`. A `tool` message answers one call
/// through `toolCallId` and must include string content.
public struct ChatMessage: Sendable, Equatable, Encodable {
  public enum Content: Sendable, Equatable {
    case text(String)
    case parts([ChatContentPart])
    /// An explicit JSON `null` (assistant tool-call history).
    case null
  }

  public var role: ChatRole
  public var name: String?
  public var refusal: String?
  /// nil leaves `content` out of the request.
  public var content: Content?
  public var toolCalls: [ChatToolCall]?
  public var toolCallId: String?
  public var reasoning: String?
  /// Alias of `reasoning` in assistant history. Send only one of the two.
  public var reasoningContent: String?
  public var reasoningDetails: [ChatReasoningDetail]?
  public var annotations: [ChatCitation]?
  /// Reuse with the original user PDF and an explicit converter.
  public var fileAnnotations: [FileAnnotation]?
  /// Inline pictures from a previous assistant reply.
  public var images: [ChatOutputImage]?
  /// Previous assistant model label. Routing uses the top-level model.
  public var model: String?

  public init(
    role: ChatRole, content: Content?, toolCalls: [ChatToolCall]? = nil, toolCallId: String? = nil,
    reasoning: String? = nil, reasoningContent: String? = nil, reasoningDetails: [ChatReasoningDetail]? = nil,
    annotations: [ChatCitation]? = nil, name: String? = nil, refusal: String? = nil,
    fileAnnotations: [FileAnnotation]? = nil, images: [ChatOutputImage]? = nil
  ) {
    self.role = role
    self.name = name
    self.refusal = refusal
    self.content = content
    self.toolCalls = toolCalls
    self.toolCallId = toolCallId
    self.reasoning = reasoning
    self.reasoningContent = reasoningContent
    self.reasoningDetails = reasoningDetails
    self.annotations = annotations
    self.fileAnnotations = fileAnnotations
    self.images = images
  }

  public static func developer(_ text: String, name: String? = nil) -> ChatMessage {
    ChatMessage(role: .developer, content: .text(text), name: name)
  }
  public static func system(_ text: String) -> ChatMessage { ChatMessage(role: .system, content: .text(text)) }
  public static func user(_ text: String) -> ChatMessage { ChatMessage(role: .user, content: .text(text)) }
  public static func user(_ parts: [ChatContentPart]) -> ChatMessage {
    ChatMessage(role: .user, content: .parts(parts))
  }
  public static func assistant(_ text: String, model: String) -> ChatMessage {
    var message = assistant(text)
    message.model = model
    return message
  }
  public static func assistant(_ text: String) -> ChatMessage {
    ChatMessage(role: .assistant, content: .text(text))
  }
  /// The answer to one tool call.
  public static func tool(callId: String, content: String) -> ChatMessage {
    ChatMessage(role: .tool, content: .text(content), toolCallId: callId)
  }

  /// Use text, imageURL with supportsToolResultImages, and file with toolResultPdfEngines.
  public static func tool(callId: String, content: [ChatContentPart]) -> ChatMessage {
    ChatMessage(role: .tool, content: .parts(content), toolCallId: callId)
  }

  /// The assistant's reply as history for the next turn: its content (left out when it had none), tool
  /// calls, citations, refusal and reasoning, unchanged.
  public static func assistant(replyingWith message: ChatResponseMessage) -> ChatMessage {
    ChatMessage(
      role: .assistant, content: message.content.map { .text($0) }, toolCalls: message.toolCalls,
      reasoning: message.reasoning, reasoningDetails: message.reasoningDetails,
      annotations: message.annotations, refusal: message.refusal, fileAnnotations: message.fileAnnotations,
      images: message.images)
  }

  private enum Keys: String, CodingKey {
    case role, content, reasoning, name, refusal, images, model
    case toolCalls = "tool_calls"
    case toolCallId = "tool_call_id"
    case reasoningContent = "reasoning_content"
    case reasoningDetails = "reasoning_details"
    case annotations
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: Keys.self)
    try container.encode(role, forKey: .role)
    try container.encodeIfPresent(name, forKey: .name)
    try container.encodeIfPresent(refusal, forKey: .refusal)
    try container.encodeIfPresent(model, forKey: .model)
    try container.encodeIfPresent(images, forKey: .images)
    switch content {
    case .text(let text)?: try container.encode(text, forKey: .content)
    case .parts(let parts)?: try container.encode(parts, forKey: .content)
    case .null?: try container.encodeNil(forKey: .content)
    case nil: break
    }
    try container.encodeIfPresent(toolCalls, forKey: .toolCalls)
    try container.encodeIfPresent(toolCallId, forKey: .toolCallId)
    try container.encodeIfPresent(reasoning, forKey: .reasoning)
    try container.encodeIfPresent(reasoningContent, forKey: .reasoningContent)
    try container.encodeIfPresent(reasoningDetails, forKey: .reasoningDetails)
    var history = (annotations ?? []).map { citation -> JSONValue in
      var fields: [String: JSONValue] = ["url": .string(citation.url)]
      if let title = citation.title { fields["title"] = .string(title) }
      if let content = citation.content { fields["content"] = .string(content) }
      if let start = citation.startIndex { fields["start_index"] = .number(Double(start)) }
      if let end = citation.endIndex { fields["end_index"] = .number(Double(end)) }
      return .object(["type": .string("url_citation"), "url_citation": .object(fields)])
    }
    if let fileAnnotations { history.append(contentsOf: fileAnnotations.map(\.raw)) }
    if annotations != nil || fileAnnotations != nil {
      try container.encode(history, forKey: .annotations)
    }
  }
}

/// Set requireParameters to request an error for unsupported optional controls.
public struct ProviderOptions: Sendable, Equatable, Encodable {
  public var requireParameters: Bool?
  /// Only true is accepted. An App can also require zero data retention.
  public var zdr: Bool?
  /// Only "deny" is accepted. This excludes training independently of ZDR.
  public var dataCollection: String?

  /// Set true to select the separately priced :tee variant. ZDR is independent.
  public var tee: Bool?

  public init(
    requireParameters: Bool? = nil, zdr: Bool? = nil, dataCollection: String? = nil,
    tee: Bool? = nil
  ) {
    self.requireParameters = requireParameters
    self.zdr = zdr
    self.dataCollection = dataCollection
    self.tee = tee
  }

  /// Map field names to descriptions for an extraction model.
  public var scaledownEntities: [String: String]?
  public init(
    scaledownEntities: [String: String], requireParameters: Bool? = nil,
    zdr: Bool? = nil, dataCollection: String? = nil
  ) {
    self.init(requireParameters: requireParameters, zdr: zdr, dataCollection: dataCollection)
    self.scaledownEntities = scaledownEntities
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encodeIfPresent(requireParameters, forKey: .requireParameters)
    try values.encodeIfPresent(zdr, forKey: .zdr)
    try values.encodeIfPresent(dataCollection, forKey: .dataCollection)
    try values.encodeIfPresent(tee, forKey: .tee)
    if let scaledownEntities {
      try values.encode(["scaledown": ["entities": scaledownEntities]], forKey: .scaledownEntities)
    }
  }
  enum CodingKeys: String, CodingKey {
    case scaledownEntities = "options"
    case requireParameters = "require_parameters"
    case zdr
    case dataCollection = "data_collection"
    case tee
  }
}

/// Restrictions available on Messages, embeddings, images and transcription.
public enum ProviderPrivacy: Sendable, Equatable {
  case zeroDataRetention
  case denyCollection
  case zeroDataRetentionAndDenyCollection

  var json: JSONValue {
    switch self {
    case .zeroDataRetention: return ["zdr": .bool(true)]
    case .denyCollection: return ["data_collection": .string("deny")]
    case .zeroDataRetentionAndDenyCollection:
      return ["zdr": .bool(true), "data_collection": .string("deny")]
    }
  }
}

/// Resolve only for price lookups and response identity. The original payload is kept for replay.
func inferenceCandidates(_ model: String?, choices: [String], tee: Bool, chat: Bool = false) -> Set<String> {
  Set(([model].compactMap { $0 } + choices).map { inferenceModel($0, tee: tee, chat: chat) })
}

func inferenceModel(_ model: String, tee: Bool, chat: Bool = false) -> String {
  let id = chat && model.hasSuffix(":online") ? String(model.dropLast(7)) : model
  return tee && !id.hasSuffix(":tee") ? id + ":tee" : id
}

func inferenceProvider(
  _ privacy: ProviderPrivacy?, tee: Bool, requireParameters: Bool?,
  scaledownEntities: [String: String]? = nil
) -> JSONValue? {
  guard tee || requireParameters != nil || scaledownEntities != nil else { return privacy?.json }
  var values = privacy?.json.objectValue ?? [:]
  if tee { values["tee"] = .bool(true) }
  if let requireParameters { values["require_parameters"] = .bool(requireParameters) }
  if let scaledownEntities {
    let entities = JSONValue.object(scaledownEntities.mapValues(JSONValue.string))
    values["options"] = .object(["scaledown": .object(["entities": entities])])
  }
  return .object(values)
}

public struct PredictionOptions: Sendable, Equatable, Encodable {
  public let type = "content"
  public let content: JSONValue
  public init(text: String) { content = .string(text) }
  public init(texts: [String]) {
    content = .array(texts.map { .object(["type": .string("text"), "text": .string($0)]) })
  }
}

/// Only select efforts published for this model. Excluding the reasoning hides it without
/// changing the output charge. A reasoning token budget and an effort are mutually exclusive.
public struct ReasoningOptions: Sendable, Equatable, Encodable {
  public var effort: String?
  public var maxTokens: Int?
  public var exclude: Bool?
  public var enabled: Bool?

  public var summary: String?
  public var context: String?

  public init(effort: String? = nil, maxTokens: Int? = nil, exclude: Bool? = nil, enabled: Bool? = nil,
              summary: String? = nil, context: String? = nil) {
    self.context = context
    self.summary = summary
    self.effort = effort
    self.maxTokens = maxTokens
    self.exclude = exclude
    self.enabled = enabled
  }

  private enum CodingKeys: String, CodingKey {
    case effort, exclude, enabled, summary, context
    case maxTokens = "max_tokens"
  }
}

public struct StreamOptions: Sendable, Equatable, Encodable {
  public var includeUsage: Bool?
  public init(includeUsage: Bool? = nil) { self.includeUsage = includeUsage }
  private enum CodingKeys: String, CodingKey { case includeUsage = "include_usage" }
}

public struct UsageOptions: Sendable, Equatable, Encodable {
  public var include: Bool?
  public init(include: Bool? = nil) { self.include = include }
}

/// A chat request: the OpenAI-compatible fields AI Pay accepts.
///
/// The SDK forwards the fields you set. Unsupported optional controls appear in
/// `ignoredParameters` on the receipt. Set `provider.requireParameters` to require support.
/// Tools, response formats and modalities still require support. Check `models.list()`.
public struct ChatParams: Sendable, Equatable {
  /// The exact id from `models.list()` (the SDK sends it unchanged).
  /// An explicit primary takes precedence over the ordered list.
  private(set) var primary: String?
  public var model: String {
    get { primary ?? models?.first ?? "" }
    set { primary = newValue }
  }
  public var models: [String]?
  var candidates: Set<String>? {
    if models == nil && route == nil { return nil }
    return inferenceCandidates(primary, choices: models ?? [], tee: provider?.tee == true, chat: true)
  }
  public var route: String?
  public var messages: [ChatMessage]
  public var maxTokens: Int?
  public var maxCompletionTokens: Int?
  public var n: Int?
  public var streamOptions: StreamOptions?
  public var usage: UsageOptions?
  public var reasoning: ReasoningOptions?
  public var reasoningEffort: String?
  public var includeReasoning: Bool?

  public var temperature: Double?
  public var topP: Double?
  public var topK: Int?
  public var minP: Double?
  public var topA: Double?
  public var frequencyPenalty: Double?
  public var presencePenalty: Double?
  public var repetitionPenalty: Double?
  public var seed: Int?
  public var stop: ChatStop?
  public var logitBias: [String: Double]?

  public var responseFormat: ChatResponseFormat?
  public var structuredOutputs: Bool?
  /// Function calling; needs a model that declares `tools` (see `aipay.capabilities`).
  public var tools: [ChatTool]?
  /// Adds one server tool after any functions. Check capabilities.webSearchMaxUses first.
  public var webSearch: WebSearchOptions?
  public var webSearchOptions: WebSearchContextOptions?
  /// Include one datetime and one webFetch tool at most, alongside search or functions.
  public var serverTools: [ServerTool]?
  /// A step threshold of 1...30. A stop list takes precedence.
  public var maxToolCalls: Int?
  /// Any matching condition can end the loop.
  public var stopServerToolsWhen: [ServerToolStop]?
  /// Legacy plugin. Use only one search form.
  public var plugins: [WebSearchPlugin]?
  /// Use one file parser without web search. Omit for native or free extraction.
  public var fileParser: FileParserPlugin?
  /// Can accompany fileParser. Compression is incompatible with hosted tools.
  public var textPlugins: [TextPlugin]?
  public var transforms: [TextTransform]?
  public var verbosity: String?
  public var provider: ProviderOptions?
  public var metadata: [String: String]?
  public var user: String?
  public var store: Bool?
  public var cacheControl: CacheControl?
  public var promptCacheOptions: PromptCacheOptions?
  public var promptCacheKey: String?
  public var sessionId: String?
  /// Optional evidence of the previous segment's metered window.
  public var continuationReceipt: String?
  public var trace: [String: JSONValue]?
  public var safetyIdentifier: String?
  public var prediction: PredictionOptions?
  public var serviceTier: String?
  public var toolChoice: ChatToolChoice?
  public var parallelToolCalls: Bool?
  /// Token log probabilities (`topLogprobs` 0–20 needs `logprobs: true`).
  public var logprobs: Bool?
  public var topLogprobs: Int?
  /// Request ["text", "image"] or ["image"] on a model with chatImageOutput.
  /// Audio requires ["text", "audio"], an audio object and streaming.
  public var modalities: [String]?
  public var audio: ChatAudioOutputParams?
  public var imageConfig: ChatImageConfig?

  /// Overrides the generated Idempotency-Key. To learn the outcome of a request whose response was
  /// lost, resend the same payload with the original key.
  public var idempotencyKey: String?
  /// Overrides the generated Replay-Key (the key of the stored response capsule); keep it as a pair
  /// with `idempotencyKey`.
  public var replayKey: String?
  /// Optional "fast" alias for priority. Omit both preferences to keep standard pricing.
  public var speed: String? = nil

  /// Uses the first name as primary without adding a separate model field.
  public init(models: [String], messages: [ChatMessage], maxTokens: Int? = nil) {
    self.models = models
    self.messages = messages
    self.maxTokens = maxTokens
  }

  public init(model: String, messages: [ChatMessage], maxTokens: Int? = nil) {
    self.primary = model
    self.messages = messages
    self.maxTokens = maxTokens
  }
}

extension ChatParams: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  // The Replay-Key decrypts the stored response: never print it.
  public var description: String {
    "ChatParams(model: \(model), messages: \(messages.count), maxTokens: \(maxTokens.map(String.init) ?? "nil"), idempotencyKey: \(idempotencyKey ?? "nil"), replayKey: \(replayKey == nil ? "nil" : "<redacted>"))"
  }
  public var debugDescription: String { description }
  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "model": model, "messages": messages, "maxTokens": maxTokens as Any,
        "idempotencyKey": idempotencyKey as Any, "replayKey": (replayKey == nil ? nil : "<redacted>") as Any,
      ], displayStyle: .struct)
  }
}

/// An approximate location the user has agreed to share with native search.
public struct WebSearchLocation: Sendable, Equatable, Encodable {
  public var city: String?
  public var country: String?
  public var region: String?
  public var timezone: String?

  public init(city: String? = nil, country: String? = nil, region: String? = nil, timezone: String? = nil) {
    self.city = city
    self.country = country
    self.region = region
    self.timezone = timezone
  }

  /// Also usable in a Responses web_search tool.
  public var json: JSONValue {
    var value: [String: JSONValue] = ["type": "approximate"]
    value["city"] = city.map(JSONValue.string)
    value["country"] = country.map(JSONValue.string)
    value["region"] = region.map(JSONValue.string)
    value["timezone"] = timezone.map(JSONValue.string)
    return .object(value)
  }

  public func encode(to encoder: any Encoder) throws { try json.encode(to: encoder) }
}

/// An empty object starts a paid Exa search with medium context or preserves an existing search.
public struct WebSearchContextOptions: Sendable, Equatable, Encodable {
  public var searchContextSize: String?
  public init(searchContextSize: String? = nil) { self.searchContextSize = searchContextSize }
  private enum CodingKeys: String, CodingKey {
    case searchContextSize = "search_context_size"
  }
}

/// Web search. Check webSearchEngines before choosing Exa. Defaults to one use.
public struct WebSearchOptions: Sendable, Equatable, Encodable {
  public var userLocation: WebSearchLocation?
  /// Omit or set to false. Uncapped searches are rejected before a hold.
  public var allowUncappedNative: Bool?
  public var engine: String?
  public var mode: String?
  public var maxUses: Int?
  public var maxResults: Int?
  public var maxTotalResults: Int?
  public var allowedDomains: [String]?
  public var excludedDomains: [String]?

  public var maxCharacters: Int?
  public var searchContextSize: String?
  public var includeDomains: [String]?
  public var excludeDomains: [String]?

  public init(engine: String? = nil, mode: String? = nil, maxUses: Int? = nil, maxResults: Int? = nil,
              maxTotalResults: Int? = nil, allowedDomains: [String]? = nil, excludedDomains: [String]? = nil) {
    self.init(engine: engine, mode: mode, maxUses: maxUses, maxResults: maxResults,
              maxTotalResults: maxTotalResults, allowedDomains: allowedDomains, excludedDomains: excludedDomains,
              maxCharacters: nil, searchContextSize: nil)
  }

  public init(engine: String? = nil, mode: String? = nil, maxUses: Int? = nil, maxResults: Int? = nil,
              maxTotalResults: Int? = nil, allowedDomains: [String]? = nil, excludedDomains: [String]? = nil,
              maxCharacters: Int? = nil, searchContextSize: String? = nil,
              includeDomains: [String]? = nil, excludeDomains: [String]? = nil,
              allowUncappedNative: Bool? = nil) {
    self.allowUncappedNative = allowUncappedNative
    self.engine = engine
    self.mode = mode
    self.maxUses = maxUses
    self.maxResults = maxResults
    self.maxTotalResults = maxTotalResults
    self.allowedDomains = allowedDomains
    self.excludedDomains = excludedDomains
    self.maxCharacters = maxCharacters
    self.searchContextSize = searchContextSize
    self.includeDomains = includeDomains
    self.excludeDomains = excludeDomains
  }

  public init(engine: String? = nil, maxUses: Int? = nil,
              allowedDomains: [String]? = nil, excludedDomains: [String]? = nil,
              userLocation: WebSearchLocation) {
    self.init(engine: engine, maxUses: maxUses, allowedDomains: allowedDomains,
              excludedDomains: excludedDomains)
    self.userLocation = userLocation
  }

  private enum CodingKeys: String, CodingKey {
    case engine, mode
    case maxUses = "max_uses"
    case maxResults = "max_results"
    case maxTotalResults = "max_total_results"
    case allowUncappedNative = "allow_uncapped_native"
    case allowedDomains = "allowed_domains"
    case excludedDomains = "excluded_domains"
    case maxCharacters = "max_characters"
    case searchContextSize = "search_context_size"
    case includeDomains = "include_domains"
    case excludeDomains = "exclude_domains"
    case userLocation = "user_location"
  }
}

private struct WebSearchTool: Encodable {
  let type = "web_search"
  let parameters: WebSearchOptions
}

public struct WebSearchPlugin: Sendable, Equatable, Encodable {
  /// Compatibility only. Put search instructions in the question.
  public var searchPrompt: String?
  public var userLocation: WebSearchLocation?
  public let id = "web"
  public var engine: String?
  public var mode: String?
  public var maxUses: Int?
  public var maxResults: Int?
  public var includeDomains: [String]?
  public var excludeDomains: [String]?

  public init(engine: String? = nil, mode: String? = nil, maxUses: Int? = nil, maxResults: Int? = nil,
              includeDomains: [String]? = nil, excludeDomains: [String]? = nil) {
    self.engine = engine
    self.mode = mode
    self.maxUses = maxUses
    self.maxResults = maxResults
    self.includeDomains = includeDomains
    self.excludeDomains = excludeDomains
  }

  public init(engine: String? = nil, maxUses: Int? = nil,
              includeDomains: [String]? = nil, excludeDomains: [String]? = nil,
              userLocation: WebSearchLocation) {
    self.init(engine: engine, maxUses: maxUses, includeDomains: includeDomains, excludeDomains: excludeDomains)
    self.userLocation = userLocation
  }

  private enum CodingKeys: String, CodingKey {
    case id, engine, mode
    case searchPrompt = "search_prompt"
    case maxUses = "max_uses"
    case maxResults = "max_results"
    case includeDomains = "include_domains"
    case excludeDomains = "exclude_domains"
    case userLocation = "user_location"
  }
}

private struct ChatPlugins: Encodable {
  let params: ChatParams

  func encode(to encoder: any Encoder) throws {
    var list = encoder.unkeyedContainer()
    for value in params.fileParser?.plugins.arrayValue ?? [] { try list.encode(value) }
    for plugin in params.plugins ?? [] { try list.encode(plugin) }
    for plugin in params.textPlugins ?? [] { try list.encode(plugin.value) }
  }
}

/// The JSON body of POST /v1/chat/completions.

struct ChatRequestBody: Encodable {
  let params: ChatParams
  let stream: Bool

  private enum Keys: String, CodingKey {
    case model, models, route, messages, temperature, seed, stop, tools, plugins, logprobs, modalities, audio, stream, transforms
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
    case n, usage, reasoning
    case streamOptions = "stream_options"
    case reasoningEffort = "reasoning_effort"
    case verbosity
    case provider
    case metadata
    case user
    case store
    case cacheControl = "cache_control"
    case promptCacheOptions = "prompt_cache_options"
    case promptCacheKey = "prompt_cache_key"
    case sessionId = "session_id"
    case continuationReceipt = "continuation_receipt"
    case trace
    case safetyIdentifier = "safety_identifier"
    case prediction
    case serviceTier = "service_tier"
    case speed
    case includeReasoning = "include_reasoning"
    case topP = "top_p"
    case webSearchOptions = "web_search_options"
    case topK = "top_k"
    case minP = "min_p"
    case topA = "top_a"
    case frequencyPenalty = "frequency_penalty"
    case presencePenalty = "presence_penalty"
    case repetitionPenalty = "repetition_penalty"
    case logitBias = "logit_bias"
    case responseFormat = "response_format"
    case structuredOutputs = "structured_outputs"
    case maxToolCalls = "max_tool_calls"
    case stopServerToolsWhen = "stop_server_tools_when"
    case imageConfig = "image_config"
    case toolChoice = "tool_choice"
    case parallelToolCalls = "parallel_tool_calls"
    case topLogprobs = "top_logprobs"
  }

  func encode(to encoder: any Encoder) throws {
    var c = encoder.container(keyedBy: Keys.self)
    try c.encodeIfPresent(params.primary, forKey: .model)
    try c.encodeIfPresent(params.models, forKey: .models)
    try c.encodeIfPresent(params.route, forKey: .route)
    try c.encode(params.messages, forKey: .messages)
    try c.encodeIfPresent(params.maxTokens, forKey: .maxTokens)
    try c.encodeIfPresent(params.maxCompletionTokens, forKey: .maxCompletionTokens)
    try c.encodeIfPresent(params.n, forKey: .n)
    try c.encodeIfPresent(params.streamOptions, forKey: .streamOptions)
    try c.encodeIfPresent(params.usage, forKey: .usage)
    try c.encodeIfPresent(params.reasoning, forKey: .reasoning)
    try c.encodeIfPresent(params.reasoningEffort, forKey: .reasoningEffort)
    try c.encodeIfPresent(params.includeReasoning, forKey: .includeReasoning)
    try c.encodeIfPresent(params.temperature, forKey: .temperature)
    try c.encodeIfPresent(params.topP, forKey: .topP)
    try c.encodeIfPresent(params.webSearchOptions, forKey: .webSearchOptions)
    try c.encodeIfPresent(params.topK, forKey: .topK)
    try c.encodeIfPresent(params.minP, forKey: .minP)
    try c.encodeIfPresent(params.topA, forKey: .topA)
    try c.encodeIfPresent(params.frequencyPenalty, forKey: .frequencyPenalty)
    try c.encodeIfPresent(params.presencePenalty, forKey: .presencePenalty)
    try c.encodeIfPresent(params.repetitionPenalty, forKey: .repetitionPenalty)
    try c.encodeIfPresent(params.seed, forKey: .seed)
    try c.encodeIfPresent(params.stop, forKey: .stop)
    try c.encodeIfPresent(params.logitBias, forKey: .logitBias)
    try c.encodeIfPresent(params.responseFormat, forKey: .responseFormat)
    try c.encodeIfPresent(params.structuredOutputs, forKey: .structuredOutputs)
    try c.encodeIfPresent(params.maxToolCalls, forKey: .maxToolCalls)
    try c.encodeIfPresent(params.stopServerToolsWhen.map(ServerToolStop.list), forKey: .stopServerToolsWhen)
    if params.tools != nil || params.webSearch != nil || params.serverTools != nil {
      var tools = c.nestedUnkeyedContainer(forKey: .tools)
      for tool in params.tools ?? [] { try tools.encode(tool) }
      if let search = params.webSearch { try tools.encode(WebSearchTool(parameters: search)) }
      for tool in params.serverTools ?? [] { try tools.encode(tool.value) }
    }
    if params.fileParser != nil && (params.plugins != nil || params.webSearch != nil) {
      throw EncodingError.invalidValue("plugins", .init(
        codingPath: encoder.codingPath, debugDescription: "Use file parsing and web search in separate requests"))
    }
    if params.fileParser != nil || params.plugins != nil || params.textPlugins != nil {
      try c.encode(ChatPlugins(params: params), forKey: .plugins)
    }
    try c.encodeIfPresent(params.transforms, forKey: .transforms)
    try c.encodeIfPresent(params.verbosity, forKey: .verbosity)
    try c.encodeIfPresent(params.provider, forKey: .provider)
    try c.encodeIfPresent(params.metadata, forKey: .metadata)
    try c.encodeIfPresent(params.user, forKey: .user)
    try c.encodeIfPresent(params.store, forKey: .store)
    try c.encodeIfPresent(params.cacheControl, forKey: .cacheControl)
    try c.encodeIfPresent(params.promptCacheOptions, forKey: .promptCacheOptions)
    try c.encodeIfPresent(params.promptCacheKey, forKey: .promptCacheKey)
    try c.encodeIfPresent(params.sessionId, forKey: .sessionId)
    try c.encodeIfPresent(params.continuationReceipt, forKey: .continuationReceipt)
    try c.encodeIfPresent(params.trace, forKey: .trace)
    try c.encodeIfPresent(params.safetyIdentifier, forKey: .safetyIdentifier)
    try c.encodeIfPresent(params.prediction, forKey: .prediction)
    try c.encodeIfPresent(params.serviceTier, forKey: .serviceTier)
    try c.encodeIfPresent(params.speed, forKey: .speed)
    try c.encodeIfPresent(params.toolChoice, forKey: .toolChoice)
    try c.encodeIfPresent(params.parallelToolCalls, forKey: .parallelToolCalls)
    try c.encodeIfPresent(params.logprobs, forKey: .logprobs)
    try c.encodeIfPresent(params.topLogprobs, forKey: .topLogprobs)
    try c.encodeIfPresent(params.modalities, forKey: .modalities)
    try c.encodeIfPresent(params.audio, forKey: .audio)
    try c.encodeIfPresent(params.imageConfig, forKey: .imageConfig)
    if stream { try c.encode(true, forKey: .stream) }
  }

  func serialized() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }
}
