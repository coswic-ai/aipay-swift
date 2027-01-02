import Foundation

/// Whether the catalog currently accepts a new request for a model (not an upstream health guarantee).
public struct ModelAvailability: Sendable, Equatable {
  /// `available` or `unavailable`.
  public let status: String
  /// Why it is unavailable (`pricing_stale`, `model_price_unavailable`, `pricing_unverified`, `batch_chat_seller_changed`, `model_retired`, …).
  public let reason: String?
  public let checkedAt: String?

  public var isAvailable: Bool { status == "available" }
}

/// Chat audio offer. A missing voice list alone does not waive the voice requirement.
public struct AudioOutputInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var required: Bool? { raw["required"]?.boolValue }
  public var voiceRequired: Bool? { raw["voice_required"]?.boolValue }
  public var billing: String? { raw["billing"]?.stringValue }
  /// Exact decimal USD amount for one generation, when billed per request.
  public var usdPerGeneration: String? { raw["usd_per_generation"]?.stringValue }
  public var formats: [String] { raw["formats"]?.stringArray ?? [] }
  public var voices: [String]? { raw["voices"]?.stringArray }
  public var streamRequired: Bool? { raw["stream_required"]?.boolValue }
}

/// What AI Pay admits on a chat model right now: each value comes from the same check the gateway runs
/// before any hold. `true` means not refused for model capability (other limits still apply).
public struct ModelCapabilities: Sendable, Equatable {
  public var audioOutput: AudioOutputInfo? {
    guard let offer = raw["audio_output"], offer.objectValue != nil else { return nil }
    return AudioOutputInfo(raw: offer)
  }

  /// Limit for the previous assistant model label, independent of routing.
  public var assistantModelMaxCharacters: Int? { raw["assistant_model"]?["maximum_characters"]?.intValue }

  /// Cumulative answer budget. Each segment is a new billed request.
  public var maxTotalOutputTokens: Int? { raw["long_decode"]?["max_total_output_tokens"]?.intValue }
  public var maxOutputTokensPerRequest: Int? { raw["long_decode"]?["max_output_tokens_per_request"]?.intValue }
  public var resumeInputReservationTokens: Int? { raw["long_decode"]?["resume_input_reservation_tokens"]?.intValue }
  public var continuationId: String? { raw["long_decode"]?["continuation_id"]?.stringValue }
  public var billedPerRequest: Bool? { raw["long_decode"]?["billed_per_request"]?.boolValue }

  public struct Parameters: Sendable, Equatable {
    public let tools: Bool
    public let toolChoice: Bool
    public let parallelToolCalls: Bool
    public let responseFormatJSONObject: Bool
    public let responseFormatJSONSchema: Bool
    public let logprobs: Bool
    public let topLogprobs: Bool
  }

  /// `text`, `image`, `audio`, `file`, `video`.
  public let inputs: [String]
  /// `text`, `audio`.
  public let outputs: [String]
  public let parameters: Parameters
  public var requiredChatParameter: String? { raw["required_chat_parameter"]?.stringValue }
  public var verbosity: Bool? { raw["verbosity"]?.boolValue }
  /// True when this route accepts POST /v1/messages. Check ModelInfo.isAvailable separately.
  public var supportsMessages: Bool { raw["messages_api"]?["endpoint"] == "/v1/messages" }
  /// Send all 1h markers before the 5m or default markers. Tool search uses a single lifetime.
  public var supportsMixedMessagesCache: Bool { raw["messages_api"]?["mixed_cache_control"]?.boolValue == true }
  /// Edit types available for forwarding. Support depends on the selected provider.
  public var messagesContextEdits: [String]? { raw["messages_api"]?["context_management"]?["edits"]?.stringArray }
  /// "provider_dependent" means the pinned model can still decline inline system entries.
  public var messagesSystemForwarding: String? { raw["messages_api"]?["system_messages"]?["forwarding"]?.stringValue }
  public var messagesSystemClearAt: [String]? { raw["messages_api"]?["system_messages"]?["clear_at"]?.stringArray }
  public var messagesSystemEfforts: [String]? { raw["messages_api"]?["system_messages"]?["effort"]?.stringArray }
  /// Choices for function tools. nil means no list was published. With tools, auto is the default.
  public var toolChoiceModes: [String]? { raw["tool_choice_modes"]?.stringArray }
  /// Values for Messages tool_choice.type. The "tool" choice also needs a name.
  public var messagesToolChoiceModes: [String]? { raw["messages_api"]?["tool_choice_modes"]?.stringArray }
  public var messagesClientToolTypes: [String]? {
    raw["messages_api"]?["client_tools"]?["types"]?.stringArray
  }
  public var messagesBashEngines: [String]? {
    raw["messages_api"]?["client_tools"]?["bash_engines"]?.stringArray
  }
  public var responsesApplyPatchEngines: [String]? {
    raw["responses_api"]?["apply_patch"]?["engines"]?.stringArray
  }
  public var responsesApplyPatchMaxSteps: Int? {
    raw["responses_api"]?["apply_patch"]?["max_steps"]?.intValue
  }
  /// Formats accepted for native custom tools. Provider support varies.
  public var responsesCustomFormats: [String]? {
    raw["responses_api"]?["client_tool_formats"]?["custom"]?.stringArray
  }
  public var responsesAllowedToolModes: [String]? {
    raw["responses_api"]?["allowed_tools"]?["modes"]?.stringArray
  }
  public var responsesToolChoiceModes: [String]? { raw["responses_api"]?["tool_choice_modes"]?.stringArray }
  public var supportsResponses: Bool { raw["responses_api"]?["endpoint"] == "/v1/responses" }
  /// True means the route declares strict function schemas. False means no declaration.
  /// AI Pay still forwards strict. Validate arguments before execution in both cases.
  public var supportsStrictToolSchemas: Bool { raw["parameters"]?["strict_tool_schemas"]?.boolValue == true }
  public var supportsToolResultImages: Bool { raw["tool_result_images"]?.boolValue == true }
  /// An empty list means this route has no advertised tool PDF input.
  public var toolResultPdfEngines: [PdfEngine] {
    raw["tool_result_pdfs"]?["engines"]?.arrayValue?.compactMap { $0.stringValue.flatMap(PdfEngine.init(rawValue:)) } ?? []
  }
  /// Select an engine explicitly if this is nil.
  public var defaultToolResultPdfEngine: PdfEngine? {
    guard let value = raw["tool_result_pdfs"]?["default_engine"]?.stringValue.flatMap(PdfEngine.init(rawValue:)),
      toolResultPdfEngines.contains(value) else { return nil }
    return value
  }
  public var supportsWebSearchOptions: Bool {
    raw["web_search"]?["forms"]?.stringArray?.contains("web_search_options") == true
  }
  public var supportsDeferLoading: Bool { raw["defer_loading"]?.boolValue == true }
  public var messagesToolSearchMaxResults: Int? { raw["messages_api"]?["tool_search"]?["max_results"]?.intValue }
  public var responsesToolSearchMaxResults: Int? { raw["responses_api"]?["tool_search"]?["max_results"]?.intValue }
  public var messagesToolSearchMaxSteps: Int? { raw["messages_api"]?["tool_search"]?["max_steps"]?.intValue }
  public var responsesToolSearchMaxSteps: Int? { raw["responses_api"]?["tool_search"]?["max_steps"]?.intValue }
  public var serverToolStopConditions: [String]? { raw["server_tool_stop_conditions"]?.stringArray }
  public var supportsDatetime: Bool { raw["server_tools"]?["datetime"]?["fee_usd"]?.stringValue == "0" }
  public var supportsWebFetch: Bool { webFetchMaxUses != nil }
  public var webFetchMaxUses: Int? { raw["server_tools"]?["web_fetch"]?["max_uses"]?.intValue }
  public var webFetchMaxContentTokens: Int? { raw["server_tools"]?["web_fetch"]?["max_content_tokens"]?.intValue }
  public var messagesWebFetchTypes: [String]? { raw["messages_api"]?["web_fetch"]?["types"]?.stringArray }
  /// nil when search is unavailable on the Messages endpoint.
  public var messagesWebSearchTypes: [String]? { raw["messages_api"]?["web_search"]?["types"]?.stringArray }
  public var messagesWebSearchMaxUses: Int? { raw["messages_api"]?["web_search"]?["max_uses_limit"]?.intValue }
  public var messagesWebSearchDefaultUses: Int? { raw["messages_api"]?["web_search"]?["default_max_uses"]?.intValue }
  public var webSearchMaxUses: Int? { raw["web_search"]?["max_uses_limit"]?.intValue }
  public var webSearchPriceUSD: String? { raw["web_search"]?["per_search_retail_usd"]?.stringValue }
  public var webSearchSupportsLocation: Bool {
    raw["web_search"]?["native_filters"]?["user_location"]?.stringValue == "approximate"
  }
  public var webSearchEngines: [String] {
    raw["web_search"]?["engines"]?.stringArray ?? raw["web_search"]?["engine"]?.stringValue.map { [$0] } ?? []
  }
  /// Price per search in USD, or nil if this mode is unavailable.
  public func exaSearchPriceUSD(mode: String = "auto") -> String? {
    raw["web_search"]?["exa"]?["modes"]?[mode]?["per_search_retail_usd"]?.stringValue
  }
  /// Equivalent to a text-only offer if an older listing lacks inputs.
  public var exaInputs: [String]? { raw["web_search"]?["exa"]?["inputs"]?.stringArray }
  public var exaPDFEngines: [String]? { raw["web_search"]?["exa"]?["pdf_engines"]?.stringArray }
  public var exaInlineOnly: Bool? { raw["web_search"]?["exa"]?["inline_only"]?.boolValue }
  public var exaTextOnly: Bool? { raw["web_search"]?["exa"]?["text_only"]?.boolValue }
  public var exaMaxResults: Int? { raw["web_search"]?["exa"]?["max_results_limit"]?.intValue }
  public var exaMaxCharacters: Int? { raw["web_search"]?["exa"]?["max_characters_limit"]?.intValue }
  public var exaDefaultMaxResults: Int? { raw["web_search"]?["exa"]?["default_max_results"]?.intValue }
  public var exaDefaultMaxCharacters: Int? { raw["web_search"]?["exa"]?["default_max_characters"]?.intValue }
  public var exaMaxInputTokensPerRound: Int? { raw["web_search"]?["exa"]?["max_input_tokens_per_round"]?.intValue }
  public var samplingParameters: [String] { raw["sampling_parameters"]?.stringArray ?? [] }
  public var automaticCacheControlTTLs: [String] { raw["prompt_cache"]?["automatic_cache_control_ttls"]?.stringArray ?? [] }
  public var promptCacheModes: [String] { raw["prompt_cache"]?["prompt_cache_options"]?["modes"]?.stringArray ?? [] }
  public var promptCacheTTLs: [String] { raw["prompt_cache"]?["prompt_cache_options"]?["ttls"]?.stringArray ?? [] }
  public var supportsPromptCacheBreakpoint: Bool { raw["prompt_cache"]?["prompt_cache_breakpoint"]?["mode"]?.stringValue == "explicit" }
  public var promptCacheBreakpointTTLs: [String] { raw["prompt_cache"]?["prompt_cache_breakpoint"]?["ttls"]?.stringArray ?? [] }
  public var cacheControlTTLs: [String] { raw["prompt_cache"]?["cache_control_ttls"]?.stringArray ?? [] }
  /// A missing catalog fact is unknown. Only offer an off switch if canDisableReasoning is true.
  public var reasoningMandatory: Bool? { raw["reasoning"]?["mandatory"]?.boolValue }
  public var canDisableReasoning: Bool { raw["reasoning"]?["can_disable"]?.boolValue == true }
  public var supportedEfforts: [String] { raw["reasoning"]?["supported_efforts"]?.stringArray ?? [] }
  public var supportsReasoningMaxTokens: Bool { raw["reasoning"]?["supports_max_tokens"]?.boolValue == true }
  /// `image_limits`, `audio_output` and `reasoning`, as published.
  public let raw: JSONValue

  init?(json: JSONValue?) {
    guard let json, json.objectValue != nil else { return nil }
    inputs = json["inputs"]?.stringArray ?? []
    outputs = json["outputs"]?.stringArray ?? []
    let p = json["parameters"]
    parameters = Parameters(
      tools: p?["tools"]?.boolValue ?? false,
      toolChoice: p?["tool_choice"]?.boolValue ?? false,
      parallelToolCalls: p?["parallel_tool_calls"]?.boolValue ?? false,
      responseFormatJSONObject: p?["response_format_json_object"]?.boolValue ?? false,
      responseFormatJSONSchema: p?["response_format_json_schema"]?.boolValue ?? false,
      logprobs: p?["logprobs"]?.boolValue ?? false,
      topLogprobs: p?["top_logprobs"]?.boolValue ?? false)
    raw = json
  }
}

/// One row of `GET /v1/models`.
///
/// A chat model may also expose the Images API. For that endpoint require `imageGeneration`
/// and use `imagePricing?.availability` when a separate price table exists. For chat, check
/// `availability` and `chatImageOutput` on the model. Absent fields are nil. `raw` keeps the whole row, including
/// the media blocks (`native_pdf_input`, `audio_input`, `image_input`, `embedding`, `image_generation`).
public struct ModelInfo: Sendable, Equatable, Identifiable {
  /// The table applies to the whole request only when total prompt tokens exceed its threshold.
  public struct InputPriceTier: Sendable, Equatable {
    public let afterPromptTokens: Int
    public let referencePricesPerMillionUUsd: [String: String]
    public let retailPricesPerMillionUUsd: [String: String]

    fileprivate init?(json: JSONValue) {
      guard let threshold = json["after_prompt_tokens"]?.intValue, threshold > 0,
        let reference = json["reference_prices_per_million_uusd"]?.stringMap,
        let retail = json["retail_prices_per_million_uusd"]?.stringMap else { return nil }
      afterPromptTokens = threshold
      referencePricesPerMillionUUsd = reference
      retailPricesPerMillionUUsd = retail
    }
  }

  public struct Pricing: Sendable, Equatable {
    /// The retail unit prices users pay, per million units, in µUSD (`in_tok`, `out_tok`, …). Final:
    /// never multiply any further ratio onto them.
    public let pricesPerMillionUUsd: [String: String]
    /// Additional rates, ordered by increasing threshold. Empty for flat prices.
    public let inputPriceTiers: [InputPriceTier]
    public let pricingPolicy: String?
    public let markupBps: Int?
    /// Expiry of this price edition: never cache prices longer than this.
    public let validUntil: String?
    public let currency: String?
    public let pricingVersion: Int?
    public let effectiveFrom: String?
  }

  /// Use exactly this id in requests.
  public let id: String
  public let ownedBy: String?
  /// `chat` (also when the server leaves it out), `embeddings` or `image_generation`.
  public let operation: String
  public let availability: ModelAvailability?
  /// Present on chat models of servers that publish it.
  public let capabilities: ModelCapabilities?
  public let pricing: Pricing
  public let defaultMaxOutputTokens: Int?
  public let hardMaxOutputTokens: Int?
  /// Operation-specific input bound (not a universal text-length formula); absent on older servers.
  public let inputTokenCap: Int?
  public let textContextTokens: Int?
  public let inputModalities: [String]?
  public let outputModalities: [String]?
  /// Precision of the upstream endpoints this model's route can reach (`fp8`, `bf16`, `unknown`, …).
  public let upstreamQuantization: [String]?
  /// True only when all reachable endpoints were listed for zero data retention (ZDR)
  /// and explicitly excluded Safety Retention. Nil when unknown. Routes can change.
  public let upstreamZeroDataRetention: Bool?
  /// True when this priced model can currently enforce provider.zdr.
  public let supportsZeroDataRetention: Bool?
  /// True for the separately priced :tee variant.
  public let tee: Bool?
  public let raw: JSONValue

  /// Announced upstream retirement date (YYYY-MM-DD, UTC).
  public var expirationDate: String? { raw["expiration_date"]?.stringValue }

  /// AI Pay's planned end of price renewals (UTC). Check availability separately.
  public var stopSellingAt: String? { raw["aipay"]?["stop_selling_at"]?.stringValue }

  /// Standard streaming ceiling. Check priority.streamMaxOutputTokens separately.
  public var streamMaxOutputTokens: Int? { raw["aipay"]?["stream_max_output_tokens"]?.intValue }

  /// Normal streaming allowance when no output limit is supplied.
  public var streamDefaultMaxOutputTokens: Int? { raw["aipay"]?["stream_default_max_output_tokens"]?.intValue }

  /// Additional output reserved once per request. The requested limit is unchanged.
  public var extraOutputTokensReserved: Int? { raw["aipay"]?["extra_output_tokens_reserved"]?.intValue }

  /// Token allowance for images alone. Text and output are reserved separately.
  public struct ImageEstimate: Sendable, Equatable {
    public let smallMaxSidePixels: Int
    public let smallImageTokens: Int
    public let tileSidePixels: Int
    public let tokensPerTile: Int
    public let initialMultiplier: Int
  }

  /// Per-request attachment limits include chat history. Absent for unsupported inputs.
  public var maximumInputImages: Int? {
    raw["aipay"]?["capabilities"]?["image_limits"]?["maximum_images"]?.intValue
  }
  public var maximumInputImageSidePixels: Int? {
    raw["aipay"]?["capabilities"]?["image_limits"]?["maximum_side_pixels"]?.intValue
  }
  public struct OriginalImageLimits: Sendable, Equatable {
    public let patchSizePixels: Int
    public let maximumPatches: Int
    public let maximumResizedSidePixels: Int?
    public let overflow: String
  }

  /// Use .imageURL(url, detail: .original) only when these limits are present.
  public var originalImageLimits: OriginalImageLimits? {
    guard let info = raw["aipay"]?["capabilities"]?["image_limits"]?["original"],
      let patch = info["patch_size_pixels"]?.intValue, patch > 0,
      let maximum = info["maximum_patches"]?.intValue, maximum > 0,
      let overflow = info["overflow"]?.stringValue, overflow == "resize" || overflow == "reject"
    else { return nil }
    let side = info["maximum_resized_side_pixels"]?.intValue
    if let side, side < 1 { return nil }
    return OriginalImageLimits(
      patchSizePixels: patch, maximumPatches: maximum,
      maximumResizedSidePixels: side, overflow: overflow)
  }

  public var audioInputFormats: [String]? {
    raw["aipay"]?["audio_input"]?["formats"]?.stringArray
  }
  public var videoInputFormats: [String]? {
    raw["aipay"]?["video_input"]?["formats"]?.stringArray
  }
  public var maximumAudioClips: Int? {
    raw["aipay"]?["audio_input"]?["maximum_clips"]?.intValue
  }
  public var maximumNativePDFs: Int? {
    raw["aipay"]?["native_pdf_input"]?["maximum_files"]?.intValue
  }
  public var supportsResponseHealing: Bool { raw["aipay"]?["response_healing"]?["supported"]?.boolValue == true }
  public var responseHealingMaxBytes: Int? { raw["aipay"]?["response_healing"]?["max_bytes"]?.intValue }
  public var supportsContextCompression: Bool { raw["aipay"]?["context_compression"]?["supported"]?.boolValue == true }
  public var contextCompressionDefault: Bool { raw["aipay"]?["context_compression"]?["default_enabled"]?.boolValue == true }
  public var compressionContextTokens: Int? { raw["aipay"]?["context_compression"]?["context_tokens"]?.intValue }
  public var youtubeInput: Bool { raw["aipay"]?["video_input"]?["youtube"]?.boolValue == true }
  public var videoProcessingModes: [String]? {
    raw["aipay"]?["video_input"]?["sampling"]?["processing"]?.stringArray
  }
  public var maximumVideoFPS: Int? {
    raw["aipay"]?["video_input"]?["sampling"]?["max_fps"]?.intValue
  }
  public var chatVideoPartTypes: [String]? {
    raw["aipay"]?["video_input"]?["chat_part_types"]?.stringArray
  }
  public var maximumInputVideos: Int? {
    raw["aipay"]?["video_input"]?["maximum_videos"]?.intValue
  }

  public var imageInputReservationLimit: Int? {
    let info = raw["aipay"]?["image_input"]
    return info?["max_input_tokens_reserved"]?.intValue ?? info?["input_tokens_reserved"]?.intValue
  }

  public var imageInputEstimate: ImageEstimate? {
    guard let info = raw["aipay"]?["image_input"],
      info["reservation"]?.stringValue == "content_estimate",
      let fields = info["estimate"],
      let side = fields["small_max_side_pixels"]?.intValue, side > 0,
      let small = fields["small_image_tokens"]?.intValue, small > 0,
      let tile = fields["tile_side_pixels"]?.intValue, tile > 0,
      let large = fields["tokens_per_tile"]?.intValue, large > 0,
      let multiplier = fields["initial_multiplier"]?.intValue, multiplier > 0
    else { return nil }
    return ImageEstimate(
      smallMaxSidePixels: side, smallImageTokens: small, tileSidePixels: tile,
      tokensPerTile: large, initialMultiplier: multiplier)
  }

  /// Decimal USD rates when sound has its own input meter.
  public var audioInputPricing: AudioInputPricing? {
    AudioInputPricing(json: raw["aipay"]?["audio_input_pricing"])
  }
  /// Upper bound for the entire prompt on video requests, including the text.
  public var videoMaxPromptTokens: Int? { raw["aipay"]?["video_input"]?["max_prompt_tokens"]?.intValue }

  private var embedding: JSONValue? { raw["aipay"]?["embedding"] }
  public var embeddingDimensions: Int? { embedding?["dimensions"]?.intValue }
  public var supportsEmbeddingDimensions: Bool { embedding?["dimensions_parameter"]?.boolValue == true }
  public var supportsGroupedEmbeddings: Bool { embedding?["contextual_documents"]?.boolValue == true }
  public var supportsBatchEmbeddings: Bool { embedding?["batch"]?.boolValue == true }
  /// Max number of texts or chunks across all documents for the batch methods.
  public var maxEmbeddingBatchSize: Int? { embedding?["max_batch_size_base64"]?.intValue }

  /// True for chat models (`/v1/chat/completions`).
  public var isChat: Bool { operation == "chat" }
  /// True when the catalog accepts a new request right now.
  public var isAvailable: Bool { availability?.isAvailable ?? false }

  init?(json: JSONValue) {
    guard let id = json["id"]?.stringValue else { return nil }
    let a = json["aipay"] ?? .object([:])
    self.id = id
    ownedBy = json["owned_by"]?.stringValue
    operation = a["operation"]?.stringValue ?? "chat"
    if let status = a["availability"]?["status"]?.stringValue {
      availability = ModelAvailability(
        status: status, reason: a["availability"]?["reason"]?.stringValue,
        checkedAt: a["availability"]?["checked_at"]?.stringValue)
    } else {
      availability = nil
    }
    capabilities = ModelCapabilities(json: a["capabilities"])
    pricing = Pricing(
      pricesPerMillionUUsd: a["prices_per_million_uusd"]?.stringMap ?? [:],
      inputPriceTiers: a["input_price_tiers"]?.arrayValue?.compactMap(InputPriceTier.init(json:)) ?? [],
      pricingPolicy: a["pricing_policy"]?.stringValue,
      markupBps: a["markup_bps"]?.intValue,
      validUntil: a["valid_until"]?.stringValue,
      currency: a["currency"]?.stringValue,
      pricingVersion: a["pricing_version"]?.intValue,
      effectiveFrom: a["effective_from"]?.stringValue)
    defaultMaxOutputTokens = a["default_max_output_tokens"]?.intValue
    hardMaxOutputTokens = a["hard_max_output_tokens"]?.intValue
    inputTokenCap = a["input_token_cap"]?.intValue
    textContextTokens = a["text_context_tokens"]?.intValue
    inputModalities = a["input_modalities"]?.stringArray
    outputModalities = a["output_modalities"]?.stringArray
    upstreamQuantization = a["upstream_quantization"]?.stringArray
    upstreamZeroDataRetention = a["upstream_zero_data_retention"]?.boolValue
    supportsZeroDataRetention = a["supports_zero_data_retention"]?.boolValue
    tee = a["tee"]?.boolValue
    raw = json
  }
}

/// Optional for older servers and models without inline media.
public struct MediaInputLimits: Sendable, Equatable {
  public let raw: JSONValue
  public var maximumDecodedBytesPerPart: Int? { raw["maximum_decoded_bytes_per_part"]?.intValue }
  public var maximumBodyBytes: Int? { raw["maximum_body_bytes"]?.intValue }
  public var maximumNonMediaBytes: Int? { raw["maximum_non_media_bytes"]?.intValue }
  public var contentLengthRequiredAboveBytes: Int? { raw["content_length_required_above_bytes"]?.intValue }
  public var maximumUrlCharacters: Int? { raw["maximum_url_characters"]?.intValue }
}

/// Public links are fetched upstream. Use inline data for zero data retention.
public struct HttpsInput: Sendable, Equatable {
  public let raw: JSONValue
  public var modalities: [String] { raw["modalities"]?.stringArray ?? [] }
  public var maximumUrlCharacters: Int? { raw["maximum_url_characters"]?.intValue }
  public var inputTokensReserved: Int? { raw["input_tokens_reserved"]?.intValue }
  public var maxTokensPerImage: Int? { raw["max_tokens_per_image"]?.intValue }
  public var zeroDataRetention: Bool? { raw["zero_data_retention"]?.boolValue }
  public var pdfEngines: [PdfEngine] {
    raw["pdf_engines"]?.arrayValue?.compactMap { $0.stringValue.flatMap(PdfEngine.init(rawValue:)) } ?? []
  }
  public var defaultPdfEngine: PdfEngine? { raw["default_pdf_engine"]?.stringValue.flatMap(PdfEngine.init(rawValue:)) }
}

/// Eligibility, limits and prices for optional faster text processing.
public struct PriorityOffer: Sendable, Equatable {
  public let raw: JSONValue
  public var serviceTier: String? { raw["service_tier"]?.stringValue }
  public var endpoints: [String] { raw["endpoints"]?.stringArray ?? [] }
  public var inputModalities: [String] { raw["input_modalities"]?.stringArray ?? [] }
  public var outputModalities: [String] { raw["output_modalities"]?.stringArray ?? [] }
  public var hostedTools: Bool? { raw["hosted_tools"]?.boolValue }
  public var supportsZeroDataRetention: Bool? { raw["supports_zero_data_retention"]?.boolValue }
  public var contextTokens: Int? { raw["context_tokens"]?.intValue }
  public var maxPromptTokens: Int? { raw["max_prompt_tokens"]?.intValue }
  public var hardMaxOutputTokens: Int? { raw["hard_max_output_tokens"]?.intValue }
  public var streamMaxOutputTokens: Int? { raw["stream_max_output_tokens"]?.intValue }
  public var samplingParameters: [String] { raw["sampling_parameters"]?.stringArray ?? [] }
  public var toolChoiceModes: [String] { raw["tool_choice_modes"]?.stringArray ?? [] }
  public var verbosity: Bool? { raw["verbosity"]?.boolValue }
  public var parameters: [String: Bool] {
    raw["parameters"]?.objectValue?.compactMapValues { $0.boolValue } ?? [:]
  }
  public var pricesPerMillionUUsd: [String: String] { raw["prices_per_million_uusd"]?.stringMap ?? [:] }
  public var referencePricesPerMillionUUsd: [String: String] { raw["reference_prices_per_million_uusd"]?.stringMap ?? [:] }
  public var retailPricesPerMillionUUsd: [String: String] { raw["retail_prices_per_million_uusd"]?.stringMap ?? [:] }
  public var inputPriceTiers: [ModelInfo.InputPriceTier] {
    raw["input_price_tiers"]?.arrayValue?.compactMap(ModelInfo.InputPriceTier.init(json:)) ?? []
  }
}

extension ModelInfo {
  public var priority: PriorityOffer? {
    guard let data = raw["aipay"]?["priority"], data.objectValue != nil else { return nil }
    return PriorityOffer(raw: data)
  }

  public var fileIdInput: FileIdInput? {
    guard let data = raw["aipay"]?["file_id_input"], data.objectValue != nil else { return nil }
    return FileIdInput(raw: data)
  }
  public var mediaInputLimits: MediaInputLimits? {
    guard let data = raw["aipay"]?["media_input_limits"], data.objectValue != nil else { return nil }
    return MediaInputLimits(raw: data)
  }
  public var httpsInput: HttpsInput? {
    guard let data = raw["aipay"]?["https_input"], data.objectValue != nil else { return nil }
    return HttpsInput(raw: data)
  }
}
