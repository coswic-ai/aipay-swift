import Foundation

/// One model tried or skipped during an ordered chat request.
public struct ModelAttempt: Sendable, Equatable {
  public let model: String
  public let status: String
  public let reason: String?
}

/// The `aipay` receipt of a chat response: the same object in non-streaming responses, in the stream's
/// receipt frame and in same-key replays.
///
/// Read billed to choose the receipt's rates. A missing served value means no speed was reported.
public struct ServiceTierReceipt: Sendable, Equatable {
  public let requested: String
  public let served: String?
  public let billed: String
  public let basis: String

  init?(json: JSONValue?) {
    guard let requested = json?["requested"]?.stringValue,
      let billed = json?["billed"]?.stringValue,
      let basis = json?["basis"]?.stringValue else { return nil }
    self.requested = requested
    served = json?["served"]?.stringValue
    self.billed = billed
    self.basis = basis
  }
}

/// Amounts are integer µUSD strings ($1 = 1,000,000 µUSD), kept as strings so nothing is rounded.
/// Names are the API's field names in lowerCamelCase, with `_uusd` written `UUsd` as in the TypeScript
/// SDK (`cost_uusd` → `costUUsd`). A field the server did not send is nil; `raw` keeps the whole object.
public struct AIPayReceipt: Sendable, Equatable {
  public var continuationReceipt: String? { raw["continuation_receipt"]?.stringValue }
  public var serviceTier: ServiceTierReceipt? { ServiceTierReceipt(json: raw["service_tier"]) }
  public var audioInputPricing: AudioInputPricing? {
    AudioInputPricing(json: raw["audio_input_pricing"])
  }
  /// False when only the combined charge could be determined.
  public var audioInputItemized: Bool? { raw["audio_input_itemized"]?.boolValue }
  public var imagePricing: ImagePricing? {
    guard let value = raw["image_pricing"], value.objectValue != nil else { return nil }
    return ImagePricing(raw: value)
  }
  public var model: String? { raw["model"]?.stringValue }
  /// Missing counts are unreported. Paid search uses a separate line.
  public var toolCallsExecuted: Int? { raw["server_tools"]?["tool_calls_executed"]?.intValue }
  public var datetimeCalls: Int? { raw["server_tools"]?["datetime"]?["calls"]?.intValue }
  public var webFetchCalls: Int? { raw["server_tools"]?["web_fetch"]?["calls"]?.intValue }
  public var includesWebSearch: Bool { raw["server_tools"]?["includes_web_search"]?.boolValue == true }
  public var datetimeFeeUSD: String? { raw["server_tools"]?["datetime"]?["fee_usd"]?.stringValue }
  public var applyPatchTurns: Int? { raw["server_tools"]?["apply_patch"]?["turns"]?.intValue }
  public var applyPatchFeeUSD: String? { raw["server_tools"]?["apply_patch"]?["fee_usd"]?.stringValue }
  public var toolSearchTurns: Int? { raw["server_tools"]?["tool_search"]?["turns"]?.intValue }
  public var toolSearchFeeUSD: String? { raw["server_tools"]?["tool_search"]?["fee_usd"]?.stringValue }
  public var webFetchFeeUSD: String? { raw["server_tools"]?["web_fetch"]?["fee_usd"]?.stringValue }
  public var attempts: [ModelAttempt]? {
    guard let items = raw["attempts"]?.arrayValue else { return nil }
    let steps: [ModelAttempt] = items.compactMap { item in
      guard let id = item["model"]?.stringValue, let status = item["status"]?.stringValue else { return nil }
      return ModelAttempt(model: id, status: status, reason: item["reason"]?.stringValue)
    }
    return steps.count == items.count ? steps : nil
  }
  public var ignoredParameters: [String]? { raw["ignored_parameters"]?.arrayValue?.compactMap { $0.stringValue } }
  /// Per-request batch thresholds including cached input. The first entry is zero.
  public var batchTierAfterPromptTokens: [Int]? {
    guard let items = raw["batch_tier_after_prompt_tokens"]?.arrayValue else { return nil }
    let thresholds = items.compactMap { $0.intValue }
    return thresholds.count == items.count ? thresholds : nil
  }
  /// The selected threshold, zero for base rates and nil when no tier applies.
  public var priceTierAfterPromptTokens: Int? { raw["price_tier_after_prompt_tokens"]?.intValue }
  public var appliedMaxOutputTokens: Int? { raw["applied_max_output_tokens"]?.intValue }
  /// Automatic duration in seconds from each start when the server supplied the end.
  public var videoSecondsLimit: Int? { raw["video_seconds_limit"]?.intValue }
  /// How to cover a longer video when an automatic duration applies.
  public var videoSecondsHint: String? { raw["video_seconds_hint"]?.stringValue }
  public var responseRepaired: Bool { raw["response_healing"]?.stringValue == "repaired" }
  public var compressionWarning: String? { raw["context_compression"]?["warning"]?.stringValue }
  public var compressionContextTokens: Int? { raw["context_compression"]?["context_tokens"]?.intValue }
  /// The limit that cut a long JSON response short, if any (time_limit or output_size_limit).
  public var cutReason: String? { raw["cut_reason"]?.stringValue }
  /// Three compatibility fields: equal to `referenceBaseUUsd`, `aipayMarkupUUsd` and
  /// `appServiceFeeUUsd`. `providerCostUUsd` is the pricing reference base, not the upstream's cost.
  public struct Breakdown: Sendable, Equatable {
    public let providerCostUUsd: String?
    public let platformFeeUUsd: String?
    public let appMarginUUsd: String?
  }

  /// What was contractually due when the charge was capped at `amountMaxUUsd`.
  public struct Computed: Sendable, Equatable {
    public let referenceBaseUUsd: String?
    public let aipayMarkupUUsd: String?
    public let modelChargeUUsd: String?
    public let appServiceFeeUUsd: String?
    public let usageTaxUUsd: String?
    public let totalUUsd: String?
  }

  /// The uncollected difference per component when the charge was capped (never charged afterwards).
  public struct ComponentShortfall: Sendable, Equatable {
    public let referenceBaseUUsd: String?
    public let aipayMarkupUUsd: String?
    public let appServiceFeeUUsd: String?
    public let usageTaxUUsd: String?
    public let totalUUsd: String?
  }

  /// Stays the same on a replay; matches the suffix after `chatcmpl_` in the response `id`.
  public let usageEventId: String?
  /// The credit reservation of this request.
  public let holdId: String?
  /// The hold ceiling frozen at request time; the actual charge is never above it.
  public let amountMaxUUsd: String?
  /// The total actual charge (compatibility alias of `totalChargedUUsd`).
  public let costUUsd: String?
  public let breakdown: Breakdown?
  public let currency: String?
  /// True when the computed amount exceeded the ceiling and only the ceiling was charged.
  public let clamped: Bool?
  /// True when this is the original result returned again for a same-key resend, not a new execution.
  public let replayed: Bool?
  /// The id of this HTTP attempt (can differ from the original shown in the Console).
  public let requestId: String?
  public let pricingSemanticsVersion: Int?
  public let pricingPolicy: String?
  public let markupBps: Int?
  public let catalogPricingVersion: Int?
  public let priceSnapshotHash: String?
  public let referenceFetchedAt: String?
  public let referenceValidUntil: String?
  public let referencePricesPerMillionUUsd: [String: String]?
  public let retailPricesPerMillionUUsd: [String: String]?
  public let referenceBaseUUsd: String?
  public let aipayMarkupUUsd: String?
  public let modelChargeUUsd: String?
  public let appServiceFeeUUsd: String?
  public let usageTaxUUsd: String?
  /// The total actual charge.
  public let totalChargedUUsd: String?
  /// The priced usage, keyed by tariff unit (for example `in_tok`, `out_tok`, `audio_out`).
  public let usage: [String: Double]?
  /// A fixed explanation when the server kept something out of the reply or its replay copy.
  public let note: String?
  /// `settled`, or `settled_capped_loss` when the charge was capped (then `computed` and
  /// `componentShortfall` are present).
  public let settlementState: String?
  public let computed: Computed?
  public let componentShortfall: ComponentShortfall?
  public let raw: JSONValue

  init(json: JSONValue) {
    usageEventId = json["usage_event_id"]?.stringValue
    holdId = json["hold_id"]?.stringValue
    amountMaxUUsd = json["amount_max_uusd"]?.stringValue
    costUUsd = json["cost_uusd"]?.stringValue
    if let b = json["breakdown"], b.objectValue != nil {
      breakdown = Breakdown(
        providerCostUUsd: b["provider_cost_uusd"]?.stringValue,
        platformFeeUUsd: b["platform_fee_uusd"]?.stringValue,
        appMarginUUsd: b["app_margin_uusd"]?.stringValue)
    } else {
      breakdown = nil
    }
    currency = json["currency"]?.stringValue
    clamped = json["clamped"]?.boolValue
    replayed = json["replayed"]?.boolValue
    requestId = json["request_id"]?.stringValue
    pricingSemanticsVersion = json["pricing_semantics_version"]?.intValue
    pricingPolicy = json["pricing_policy"]?.stringValue
    markupBps = json["markup_bps"]?.intValue
    catalogPricingVersion = json["catalog_pricing_version"]?.intValue
    priceSnapshotHash = json["price_snapshot_hash"]?.stringValue
    referenceFetchedAt = json["reference_fetched_at"]?.stringValue
    referenceValidUntil = json["reference_valid_until"]?.stringValue
    referencePricesPerMillionUUsd = json["reference_prices_per_million_uusd"]?.stringMap
    retailPricesPerMillionUUsd = json["retail_prices_per_million_uusd"]?.stringMap
    referenceBaseUUsd = json["reference_base_uusd"]?.stringValue
    aipayMarkupUUsd = json["aipay_markup_uusd"]?.stringValue
    modelChargeUUsd = json["model_charge_uusd"]?.stringValue
    appServiceFeeUUsd = json["app_service_fee_uusd"]?.stringValue
    usageTaxUUsd = json["usage_tax_uusd"]?.stringValue
    totalChargedUUsd = json["total_charged_uusd"]?.stringValue
    if let members = json["usage"]?.objectValue {
      var usage: [String: Double] = [:]
      for (unit, value) in members { if let number = value.doubleValue { usage[unit] = number } }
      self.usage = usage
    } else {
      usage = nil
    }
    note = json["note"]?.stringValue
    settlementState = json["settlement_state"]?.stringValue
    if let c = json["computed"], c.objectValue != nil {
      computed = Computed(
        referenceBaseUUsd: c["reference_base_uusd"]?.stringValue,
        aipayMarkupUUsd: c["aipay_markup_uusd"]?.stringValue,
        modelChargeUUsd: c["model_charge_uusd"]?.stringValue,
        appServiceFeeUUsd: c["app_service_fee_uusd"]?.stringValue,
        usageTaxUUsd: c["usage_tax_uusd"]?.stringValue,
        totalUUsd: c["total_uusd"]?.stringValue)
    } else {
      computed = nil
    }
    if let s = json["component_shortfall"], s.objectValue != nil {
      componentShortfall = ComponentShortfall(
        referenceBaseUUsd: s["reference_base_uusd"]?.stringValue,
        aipayMarkupUUsd: s["aipay_markup_uusd"]?.stringValue,
        appServiceFeeUUsd: s["app_service_fee_uusd"]?.stringValue,
        usageTaxUUsd: s["usage_tax_uusd"]?.stringValue,
        totalUUsd: s["total_uusd"]?.stringValue)
    } else {
      componentShortfall = nil
    }
    raw = json
  }
}

/// Exact USD decimal strings. A "second" counter displays its rate per minute.
public struct AudioInputPricing: Sendable, Equatable {
  public let raw: JSONValue
  public var unit: String? { raw["unit"]?.stringValue }
  public var usdPerMinute: String? { raw["usd_per_minute"]?.stringValue }
  public var cacheUsdPerMinute: String? { raw["cache_usd_per_minute"]?.stringValue }
  public var usdPerMillionTokens: String? { raw["usd_per_million_tokens"]?.stringValue }
  public var cacheUsdPerMillionTokens: String? { raw["cache_usd_per_million_tokens"]?.stringValue }

  init?(json: JSONValue?) {
    guard let json, json.objectValue != nil else { return nil }
    raw = json
  }
}

/// Options billed on a token-priced image. An invoice can include unsplit input.
public struct ImagePricing: Sendable, Equatable {
  public let raw: JSONValue
  public var basis: String? { raw["basis"]?.stringValue }
  public var requestedImages: Int? { raw["requested_images"]?.intValue }
  public var lowerPriceApplied: Bool? { raw["lower_price_applied"]?.boolValue }
  public var unallocatedPromptTokens: Int? { raw["unallocated_prompt_tokens"]?.intValue }
  public var size: String? { raw["size"]?.stringValue }
  public var quality: String? { raw["quality"]?.stringValue }
  public var qualitySelectedByAIPay: Bool? { raw["quality_selected_by_aipay"]?.boolValue }
  public var resolution: String? { raw["resolution"]?.stringValue }
  public var resolutionSelectedByAIPay: Bool? { raw["resolution_selected_by_aipay"]?.boolValue }
}
