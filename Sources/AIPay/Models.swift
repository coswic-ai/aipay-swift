import Foundation

/// Whether the catalog currently accepts a new request for a model (not an upstream health guarantee).
public struct ModelAvailability: Sendable, Equatable {
  /// `available` or `unavailable`.
  public let status: String
  /// Why it is unavailable (`pricing_stale`, `model_price_unavailable`, `pricing_unverified`, …).
  public let reason: String?
  public let checkedAt: String?

  public var isAvailable: Bool { status == "available" }
}

/// What AI Pay admits on a chat model right now: each value comes from the same check the gateway runs
/// before any hold. `true` means not refused for model capability (other limits still apply).
public struct ModelCapabilities: Sendable, Equatable {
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
  public var verbosity: Bool? { raw["verbosity"]?.boolValue }
  public var webSearchMaxUses: Int? { raw["web_search"]?["max_uses_limit"]?.intValue }
  public var webSearchPriceUSD: String? { raw["web_search"]?["per_search_retail_usd"]?.stringValue }
  public var samplingParameters: [String] { raw["sampling_parameters"]?.stringArray ?? [] }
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
/// Select the operation first (an absent `operation` is chat), then current availability and the
/// capabilities you need. A field the server did not send is nil; `raw` keeps the whole row, including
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
  /// Whether the upstream's zero-data-retention list includes every endpoint this route can reach
  /// (the upstream's list, not an AI Pay guarantee); nil when not known.
  public let upstreamZeroDataRetention: Bool?
  public let raw: JSONValue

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
    raw = json
  }
}
