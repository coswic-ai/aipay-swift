import Foundation

extension AIPayClient {
  public var audio: Audio { Audio(transcriptions: Transcriptions(core: core), speech: Speech(core: core)) }
  public var embeddings: Embeddings { Embeddings(core: core) }
  public var images: Images { Images(core: core) }

  public struct Audio: Sendable {
    public let transcriptions: Transcriptions
    public let speech: Speech
  }

  public struct Transcriptions: Sendable {
    let core: ClientCore

    /// One audio file. Use a format and response format published for this model.
    public func create(
      model: String, inputAudio: TranscriptionAudio, language: String? = nil, prompt: String? = nil,
      responseFormat: String? = nil, keyterms: [String]? = nil, diarize: Bool? = nil,
      timestampGranularities: [String]? = nil,
      idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil,
      user: String? = nil, sessionId: String? = nil, trace: [String: JSONValue]? = nil
    ) async throws -> TranscriptionResult {
      guard validBase64(inputAudio.data, maximum: 24_000_000) else { throw MediaError.invalidAudio }
      var payload: [String: JSONValue] = [
        "model": .string(model),
        "input_audio": ["format": .string(inputAudio.format), "data": .string(inputAudio.data)],
      ]
      payload["provider"] = provider?.json
      payload["user"] = user.map(JSONValue.string)
      payload["session_id"] = sessionId.map(JSONValue.string)
      payload["trace"] = trace.map(JSONValue.object)
      payload["language"] = language.map(JSONValue.string)
      payload["keyterms"] = keyterms.map { .array($0.map(JSONValue.string)) }
      payload["diarize"] = diarize.map(JSONValue.bool)
      payload["timestamp_granularities"] = timestampGranularities.map { .array($0.map(JSONValue.string)) }
      payload["prompt"] = prompt.map(JSONValue.string)
      payload["response_format"] = responseFormat.map(JSONValue.string)
      return try await core.postMedia(
        "/v1/audio/transcriptions", payload: payload, idempotencyKey: idempotencyKey, replayKey: replayKey
      ) { json, receipt, keys in
        let text = json["text"]?.stringValue
        let seconds = json["usage"]?["seconds"]?.doubleValue
        if json["usage"] != nil {
          guard json["usage"]?["type"]?.stringValue == "duration", let seconds, seconds.isFinite,
            seconds >= 0 else { throw MediaError.invalidResponse }
        }
        if json["text"] != nil {
          guard text != nil, seconds != nil else { throw MediaError.invalidResponse }
        } else if receipt.replayed != true {
          throw MediaError.invalidResponse
        }
        return TranscriptionResult(
          model: model, text: text, seconds: seconds, aipay: receipt, requestKeys: keys, raw: json)
      }
    }
  }

  public struct Embeddings: Sendable {
    let core: ClientCore

    /// Embed one batch with a single charge. Check the model's Base64 limit before sending.
    public func createBatch(
      model: String, inputs: [String], dimensions: Int? = nil, inputType: String? = nil,
      idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil,
      user: String? = nil, sessionId: String? = nil, trace: [String: JSONValue]? = nil
    ) async throws -> EmbeddingBatchResult {
      guard !inputs.isEmpty, !inputs.contains(where: \.isEmpty),
        inputType == nil || inputType == "query" || inputType == "document"
      else { throw MediaError.invalidInput }
      return try await indexed(
        model: model, input: .array(inputs.map(JSONValue.string)), counts: inputs.map { _ in 1 },
        dimensions: dimensions, inputType: inputType, idempotencyKey: idempotencyKey, replayKey: replayKey, provider: provider,
        user: user, sessionId: sessionId, trace: trace)
    }

    /// Embed each document together. The output has the same document and chunk positions.
    public func createGrouped(
      model: String, documents: [[String]], dimensions: Int? = nil,
      idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil,
      user: String? = nil, sessionId: String? = nil, trace: [String: JSONValue]? = nil
    ) async throws -> EmbeddingGroupedResult {
      guard !documents.isEmpty, documents.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isEmpty) })
      else { throw MediaError.invalidInput }
      let batch = try await indexed(
        model: model, input: .array(documents.map { .array($0.map(JSONValue.string)) }),
        counts: documents.map(\.count), dimensions: dimensions, inputType: "document",
        idempotencyKey: idempotencyKey, replayKey: replayKey, provider: provider,
        user: user, sessionId: sessionId, trace: trace)
      var offset = 0
      var grouped: [[[Float]]] = []
      if !batch.vectors.isEmpty {
        for document in documents {
          grouped.append(Array(batch.vectors[offset..<(offset + document.count)]))
          offset += document.count
        }
      }
      return EmbeddingGroupedResult(
        model: model, documents: grouped, dimensions: batch.dimensions, aipay: batch.aipay,
        requestKeys: batch.requestKeys)
    }

    private func indexed(
      model: String, input: JSONValue, counts: [Int], dimensions: Int?, inputType: String?,
      idempotencyKey: String?, replayKey: String?, provider: ProviderPrivacy?,
      user: String?, sessionId: String?, trace: [String: JSONValue]?
    ) async throws -> EmbeddingBatchResult {
      if let dimensions, !(1...16_384).contains(dimensions) { throw MediaError.invalidInput }
      var payload: [String: JSONValue] = [
        "model": .string(model), "input": input, "encoding_format": "base64",
      ]
      payload["provider"] = provider?.json
      payload["user"] = user.map(JSONValue.string)
      payload["session_id"] = sessionId.map(JSONValue.string)
      payload["trace"] = trace.map(JSONValue.object)
      payload["input_type"] = inputType.map(JSONValue.string)
      payload["dimensions"] = dimensions.map { .number(Double($0)) }
      let expected = counts.reduce(0, +)
      return try await core.postMedia(
        "/v1/embeddings", payload: payload, idempotencyKey: idempotencyKey, replayKey: replayKey,
        limit: 4_194_304
      ) { json, receipt, keys in
        guard json["object"]?.stringValue == "list", let items = json["data"]?.arrayValue,
          items.count == expected || (items.isEmpty && receipt.replayed == true)
        else { throw MediaError.invalidResponse }
        if let usage = json["usage"] {
          guard let n = usage["prompt_tokens"]?.intValue, n >= 0, usage["total_tokens"]?.intValue == n
          else { throw MediaError.invalidResponse }
        }
        let hasDocuments = inputType == "document" || items.first?["document_index"] != nil
        var docs: [Int] = []
        if hasDocuments && !items.isEmpty {
          guard inputType != "query" else { throw MediaError.invalidResponse }
          for (index, count) in counts.enumerated() {
            docs.append(contentsOf: repeatElement(index, count: count))
          }
        }
        let resized = dimensions != nil && receipt.ignoredParameters?.contains("dimensions") != true
        var ordered = [[Float]?](repeating: nil, count: items.count)
        var width: Int?
        for item in items {
          guard item["object"]?.stringValue == "embedding", let i = item["index"]?.intValue,
            ordered.indices.contains(i), ordered[i] == nil,
            hasDocuments ? item["document_index"]?.intValue == docs[i] : item["document_index"] == nil,
            let encoded = item["embedding"]?.stringValue,
            (1...87_384).contains(encoded.utf8.count), let data = Data(base64Encoded: encoded),
            data.base64EncodedString() == encoded, (4...65_536).contains(data.count), data.count % 4 == 0,
            !resized || data.count / 4 == dimensions, width == nil || width == data.count / 4
          else { throw MediaError.invalidResponse }
          width = data.count / 4
          ordered[i] = try data.withUnsafeBytes { bytes -> [Float] in
            var result: [Float] = []
            result.reserveCapacity(bytes.count / 4)
            for offset in stride(from: 0, to: bytes.count, by: 4) {
              let value = bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
              let coordinate = Float(bitPattern: UInt32(littleEndian: value))
              guard coordinate.isFinite else { throw MediaError.invalidResponse }
              result.append(coordinate)
            }
            return result
          }
        }
        return EmbeddingBatchResult(
          model: model, vectors: ordered.compactMap { $0 }, dimensions: width, aipay: receipt,
          requestKeys: keys)
      }
    }

    /// One string and one float vector. Needs the ai.embeddings.create and wallet.charge scopes.
    public func create(
      model: String, input: String, encodingFormat: String? = nil, idempotencyKey: String? = nil,
      replayKey: String? = nil, inputType: String? = nil, provider: ProviderPrivacy? = nil,
      user: String? = nil, sessionId: String? = nil, trace: [String: JSONValue]? = nil
    ) async throws -> EmbeddingResult {
      guard !input.isEmpty, input.utf8.count <= 32_768, encodingFormat == nil || encodingFormat == "float",
        inputType == nil || inputType == "document" || inputType == "query"
      else { throw MediaError.invalidInput }
      var payload: [String: JSONValue] = ["model": .string(model), "input": .string(input)]
      payload["encoding_format"] = encodingFormat.map(JSONValue.string)
      payload["provider"] = provider?.json
      payload["user"] = user.map(JSONValue.string)
      payload["session_id"] = sessionId.map(JSONValue.string)
      payload["trace"] = trace.map(JSONValue.object)
      payload["input_type"] = inputType.map(JSONValue.string)
      return try await core.postMedia(
        "/v1/embeddings", payload: payload, idempotencyKey: idempotencyKey, replayKey: replayKey, limit: 1_048_576
      ) { json, receipt, keys in
        guard json["object"]?.stringValue == "list", let items = json["data"]?.arrayValue,
          items.count == 1 || (items.isEmpty && receipt.replayed == true)
        else { throw MediaError.invalidResponse }
        let data = try items.map { item in
          guard item["object"]?.stringValue == "embedding", item["index"]?.intValue == 0,
            let values = item["embedding"]?.arrayValue, (1...16_384).contains(values.count)
          else { throw MediaError.invalidResponse }
          let vector = try values.map { value -> Double in
            guard let number = value.doubleValue, number.isFinite else { throw MediaError.invalidResponse }
            return number
          }
          return EmbeddingItem(embedding: vector)
        }
        if let usage = json["usage"] {
          guard let tokens = usage["prompt_tokens"]?.intValue, tokens >= 0, usage["total_tokens"]?.intValue == tokens
          else { throw MediaError.invalidResponse }
        }
        return EmbeddingResult(model: model, data: data, aipay: receipt, requestKeys: keys, raw: json)
      }
    }
  }

  public struct Images: Sendable {
    let core: ClientCore

    /// Generates both keys by default. Save them with the payload for encrypted image recovery.
    public func generate(
      model: String, prompt: String? = nil, n: Int? = nil, aspectRatio: String? = nil, outputFormat: String? = nil,
      idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil,
      inputReferences: [ImageReference]? = nil, resolution: String? = nil, size: String? = nil,
      background: String? = nil, seed: Int? = nil, responseFormat: String? = nil,
      user: String? = nil, quality: String? = nil, style: String? = nil,
      moderation: String? = nil, outputCompression: Int? = nil, stream: Bool? = nil,
      requireParameters: Bool? = nil, imageEditDetails: [ImageEditDetail]? = nil,
      sessionId: String? = nil, trace: [String: JSONValue]? = nil
    ) async throws -> ImageGenerationResult {
      guard (1...10).contains(n ?? 1) else { throw MediaError.invalidInput }
      var payload: [String: JSONValue] = ["model": .string(model)]
      if let prompt {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          prompt.utf8.count <= 16_384 else { throw MediaError.invalidInput }
        payload["prompt"] = .string(prompt)
      } else if inputReferences?.isEmpty != false {
        throw MediaError.invalidInput
      }
      if let seed, !(-9_007_199_254_740_991...9_007_199_254_740_991).contains(seed) {
        throw MediaError.invalidInput
      }
      payload["provider"] = inferenceProvider(provider, tee: false, requireParameters: requireParameters)
      payload["input_references"] = inputReferences.map { .array($0.map(\.json)) }
      payload["resolution"] = resolution.map(JSONValue.string)
      payload["size"] = size.map(JSONValue.string)
      payload["background"] = background.map(JSONValue.string)
      payload["seed"] = seed.map { .number(Double($0)) }
      payload["response_format"] = responseFormat.map(JSONValue.string)
      payload["user"] = user.map(JSONValue.string)
      payload["session_id"] = sessionId.map(JSONValue.string)
      payload["trace"] = trace.map(JSONValue.object)
      payload["quality"] = quality.map(JSONValue.string)
      payload["style"] = style.map(JSONValue.string)
      payload["moderation"] = moderation.map(JSONValue.string)
      payload["output_compression"] = outputCompression.map { .number(Double($0)) }
      payload["image_edit_details"] = imageEditDetails.map { .array($0.map(\.json)) }
      payload["stream"] = stream.map(JSONValue.bool)
      payload["n"] = n.map { .number(Double($0)) }
      payload["aspect_ratio"] = aspectRatio.map(JSONValue.string)
      payload["output_format"] = outputFormat.map(JSONValue.string)
      return try await core.postMedia(
        "/v1/images", payload: payload, idempotencyKey: idempotencyKey, replayKey: replayKey ?? generateReplayKey()
      ) { json, receipt, keys in
        guard let items = json["data"]?.arrayValue, items.count <= (n ?? 1),
          items.isEmpty ? receipt.replayed == true : (json["created"]?.intValue ?? -1) >= 0
        else { throw MediaError.invalidResponse }
        var decodedBytes = 0
        let data = try items.map { item in
          guard let bytes = item["b64_json"]?.stringValue, validBase64(bytes, maximum: 16_777_216),
            let type = item["media_type"]?.stringValue,
            ["image/png", "image/jpeg", "image/webp", "image/gif", "image/svg+xml"].contains(type)
          else { throw MediaError.invalidResponse }
          let padding = bytes.hasSuffix("==") ? 2 : (bytes.hasSuffix("=") ? 1 : 0)
          decodedBytes += bytes.utf8.count / 4 * 3 - padding
          guard decodedBytes <= 12_582_912 else { throw MediaError.invalidResponse }
          return GeneratedImage(b64JSON: bytes, mediaType: type)
        }
        if let usage = json["usage"] {
          guard let count = usage["image_count"]?.intValue, count >= 0, items.isEmpty || count == items.count
          else { throw MediaError.invalidResponse }
        }
        return ImageGenerationResult(model: model, data: data, aipay: receipt, requestKeys: keys, raw: json)
      }
    }
  }
}

/// In-memory file bytes, sent as standard padded base64 without a URL prefix.
public struct TranscriptionAudio: Sendable {
  public let data: String
  public let format: String

  public init(data: String, format: String) {
    self.data = data
    self.format = format
  }

  public init(bytes: Data, format: String) {
    self.init(data: bytes.base64EncodedString(), format: format)
  }
}

extension TranscriptionAudio: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "TranscriptionAudio(data: <redacted>)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror {
    Mirror(self, children: ["data": "<redacted>"], displayStyle: .struct)
  }
}

public struct TranscriptionResult: Sendable {
  public let model: String
  /// Nil on a receipt-only replay. An empty string is a valid silent transcript.
  public let text: String?
  public let seconds: Double?
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  /// The optional breakdown is available only when all three counts agree.
  private var counts: (input: Int, output: Int, total: Int)? {
    guard let usage = raw["usage"],
      let input = usage["input_tokens"]?.intValue, input >= 0,
      let output = usage["output_tokens"]?.intValue, output >= 0,
      let total = usage["total_tokens"]?.intValue, total >= 0,
      total < 9_007_199_254_740_992, total - input == output
    else { return nil }
    return (input, output, total)
  }
  public var inputTokens: Int? { counts?.input }
  public var outputTokens: Int? { counts?.output }
  public var totalTokens: Int? { counts?.total }
  public var confidence: Double? { raw["confidence"]?.doubleValue }
  public var languageConfidence: Double? { raw["language_confidence"]?.doubleValue }
  /// Entity offsets count characters from zero. end_char is exclusive.
  public var entities: [JSONValue]? { raw["entities"]?.arrayValue }
  /// Word times and optional speaker, speaker_label fields from verbose_json.
  public var words: [JSONValue]? { raw["words"]?.arrayValue }
  public var segments: [JSONValue]? { raw["segments"]?.arrayValue }
  /// The complete response, including verbose segments and words when supplied.
  public let raw: JSONValue
}

/// Each vector corresponds to the input at the same index. A receipt-only replay has no vectors or width.
public struct EmbeddingBatchResult: Sendable {
  public let model: String
  public let vectors: [[Float]]
  public let dimensions: Int?
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
}

/// Vectors indexed by document, then chunk. A receipt-only replay has no documents or width.
public struct EmbeddingGroupedResult: Sendable {
  public let model: String
  public let documents: [[[Float]]]
  public let dimensions: Int?
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
}

public struct EmbeddingItem: Sendable {
  public let embedding: [Double]
}

public struct EmbeddingResult: Sendable {
  public let model: String
  /// Empty on a receipt-only replay.
  public let data: [EmbeddingItem]
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let raw: JSONValue
}

/// A public HTTPS link or an inline image data URL for image editing.
public typealias ImageReference = VideoReferenceImage

/// Compatibility input only. State is ignored and strict requests reject it.
public struct ImageEditDetail: Sendable, CustomStringConvertible {
  let json: JSONValue
  public var description: String { "ImageEditDetail(redacted)" }

  public init(format: String, data: String, id: String? = nil) {
    var value: [String: JSONValue] = [
      "type": .string("image_edit.encrypted"), "format": .string(format), "data": .string(data),
    ]
    value["id"] = id.map(JSONValue.string)
    json = .object(value)
  }
}

/// Limits for explicit WIDTHxHEIGHT values. A resolution tier uses a separate menu.
public struct ImagePixelSize: Sendable, Equatable {
  public let raw: JSONValue
  public var multiple: Int? { raw["multiple"]?.intValue }
  public var maximumSide: Int? { raw["maximum_side"]?.intValue }
  public var maximumAspectRatio: Int? { raw["maximum_aspect_ratio"]?.intValue }
  public var minimumSide: Int? { raw["minimum_side"]?.intValue }
  public var minimumPixels: Int? { raw["minimum_pixels"]?.intValue }
  public var maximumPixels: Int? { raw["maximum_pixels"]?.intValue }
  public var defaultOutputFormat: String? { raw["default_output_format"]?.stringValue }
  public func maximumImagesAtAutomaticSize(format: String) -> Int? {
    raw["automatic_size_maximum_images_by_format"]?[format]?.intValue
  }
}

/// Retail USD per output plus the optional per-input or per-request charge.
public struct ImageTierPrice: Sendable, Equatable {
  public let raw: JSONValue
  public var resolution: String? { raw["resolution"]?.stringValue }
  public var quality: String? { raw["quality"]?.stringValue }
  public var usdPerImage: String? { raw["usd_per_image"]?.stringValue }
  public var referenceUnit: String? { raw["reference"]?["unit"]?.stringValue }
  public var referenceUSD: String? { raw["reference"]?["usd"]?.stringValue }
}

public struct ImageGenerationInfo: Sendable, Equatable {
  public let raw: JSONValue
  /// Completed-image events. The SDK returns a single result after the receipt.
  public var stream: Bool? { raw["stream"]?.boolValue }
  /// False when previews are unavailable.
  public var partialImages: Bool? { raw["partial_images"]?.boolValue }
  public var tierPrices: [ImageTierPrice] {
    raw["tier_prices"]?.arrayValue?.compactMap { value in
      value.objectValue == nil ? nil : ImageTierPrice(raw: value)
    } ?? []
  }
  public var promptInput: String? { raw["prompt_input"]?.stringValue }
  public var minimumReferenceImages: Int? { raw["minimum_reference_images"]?.intValue }
  public var maximumImagesWithReferences: Int? { raw["maximum_images_with_references"]?.intValue }
  public var maximumImagesWithoutEditRatio: Int? { raw["maximum_images_without_edit_ratio"]?.intValue }
  public var batchResolution: String? { raw["batch_resolution"]?.stringValue }
  public var editAspectRatio: String? { raw["edit_aspect_ratio"]?.stringValue }
  public var editAspectRatioResolutions: [String] { raw["edit_aspect_ratio_resolutions"]?.stringArray ?? [] }
  public var defaultQuality: String? { raw["default_quality"]?.stringValue }
  public var defaultEditQuality: String? { raw["default_edit_quality"]?.stringValue }
  public var minimumPromptTokensPerImage: Int? { raw["minimum_prompt_tokens_per_image"]?.intValue }
  public var outputTokenBasis: String? { raw["output_token_basis"]?.stringValue }
  public var billing: String? { raw["billing"]?.stringValue }
  public var usdPerOutputMegapixel: String? { raw["usd_per_output_megapixel"]?.stringValue }
  public var usdPerInputMegapixel: String? { raw["usd_per_input_megapixel"]?.stringValue }
  public var inlineReferencesOnly: Bool? { raw["inline_references_only"]?.boolValue }
  public var defaultPixelSize: String? { raw["default_pixel_size"]?.stringValue }
  public var referenceBilling: String? { raw["reference_billing"]?.stringValue }
  public var reservedTokensPerReference: Int? { raw["reserved_tokens_per_reference"]?.intValue }
  public var reservedPromptOverheadTokens: Int? { raw["reserved_prompt_overhead_tokens"]?.intValue }
  public var reservedTextTokens: Int? { raw["reserved_text_tokens"]?.intValue }
  public var autoOutputTokensReservedPerImage: Int? { raw["auto_output_tokens_reserved_per_image"]?.intValue }
  public var supportsOutputCompression: Bool? { raw["output_compression"]?.boolValue }
  public var qualities: [String] { raw["qualities"]?.stringArray ?? [] }
  public var qualityFallback: [String] { raw["quality_fallback"]?.stringArray ?? [] }
  public var pixelSize: ImagePixelSize? {
    guard let value = raw["pixel_size"], value.objectValue != nil else { return nil }
    return ImagePixelSize(raw: value)
  }

  /// Nil selects a fixed-size offer with no resolution parameter.
  public func outputTokensPerImage(at resolution: String? = nil) -> Int? {
    raw["output_tokens_per_image"]?.arrayValue?.first {
      $0["resolution"]?.stringValue == resolution
    }?["tokens"]?.intValue
  }

  public var maximumImages: Int? { raw["maximum_images"]?.intValue }
  public var maxReferenceImages: Int? { raw["max_reference_images"]?.intValue }
  public var minimumReferenceSidePixels: Int? { raw["minimum_reference_side_pixels"]?.intValue }
  public var maximumReferenceSidePixels: Int? { raw["maximum_reference_side_pixels"]?.intValue }
  public var maximumReferencePixels: Int? { raw["maximum_reference_pixels"]?.intValue }
  public var maximumBodyBytes: Int? { raw["maximum_body_bytes"]?.intValue }
  public var resolutions: [String] { raw["resolutions"]?.stringArray ?? [] }
  public var defaultResolution: String? { raw["default_resolution"]?.stringValue }
  public var backgrounds: [String] { raw["backgrounds"]?.stringArray ?? [] }
  public var outputFormats: [String] { raw["output_formats"]?.stringArray ?? [] }
  public var aspectRatios: [String] { raw["aspect_ratios"]?.stringArray ?? [] }
  public var seed: Bool? { raw["seed"]?.boolValue }
  public var replayKeyRequired: Bool? { raw["replay_key_required"]?.boolValue }

  /// Zero means the requested format does not fit. Unknown choices return nil.
  public func maximumImages(at resolution: String, format: String? = nil) -> Int? {
    let tier = raw["resolution_limits"]?.arrayValue?.first { $0["resolution"]?.stringValue == resolution }
    if let format { return tier?["by_format"]?[format]?.intValue }
    return tier?["maximum_images"]?.intValue
  }
}

/// Limits on images returned inside Chat Completions. A nil streaming count means no count cap.
public struct ChatImageOutputInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var stream: Bool? { raw["stream"]?.boolValue }
  public var field: String? { raw["field"]?.stringValue }
  public var encoding: String? { raw["encoding"]?.stringValue }
  public var imageSizes: [String] { raw["image_sizes"]?.stringArray ?? [] }
  public var maximumImages: Int? { raw["maximum_images"]?.intValue }
  public var maximumImageBytes: Int? { raw["maximum_image_bytes"]?.intValue }
  public var maximumTotalImageBytes: Int? { raw["maximum_total_image_bytes"]?.intValue }
  public var maximumResponseBytes: Int? { raw["maximum_response_bytes"]?.intValue }
  public var maximumStreamLineBytes: Int? { raw["maximum_stream_line_bytes"]?.intValue }
  public var streamMaximumImages: Int? { raw["stream_maximum_images"]?.intValue }
  public var streamMaximumTotalImageBytes: Int? { raw["stream_maximum_total_image_bytes"]?.intValue }
  public var assistantImages: Bool? { raw["assistant_images"]?.boolValue }
  public var maximumEditBodyBytes: Int? { raw["maximum_edit_body_bytes"]?.intValue }
  public var encryptedHistoryForwarded: Bool? { raw["encrypted_history_forwarded"]?.boolValue }
  public var replay: String? { raw["replay"]?.stringValue }
}

/// Price table and availability for /v1/images when the model's main price is for chat.
public struct ImageEndpointPricing: Sendable, Equatable {
  public let raw: JSONValue
  public var endpoint: String? { raw["endpoint"]?.stringValue }
  public var inputModalities: [String] { raw["input_modalities"]?.stringArray ?? [] }
  public var outputModalities: [String] { raw["output_modalities"]?.stringArray ?? [] }
  public var supportsZeroDataRetention: Bool? { raw["supports_zero_data_retention"]?.boolValue }
  public var pricesPerMillionUUsd: [String: String] { raw["prices_per_million_uusd"]?.stringMap ?? [:] }
  public var currency: String? { raw["currency"]?.stringValue }
  public var pricingVersion: Int? { raw["pricing_version"]?.intValue }
  public var pricingPolicy: String? { raw["pricing_policy"]?.stringValue }
  public var markupBps: Int? { raw["markup_bps"]?.intValue }
  public var referenceBasis: String? { raw["reference_basis"]?.stringValue }
  public var referencePricesPerMillionUUsd: [String: String] { raw["reference_prices_per_million_uusd"]?.stringMap ?? [:] }
  public var retailPricesPerMillionUUsd: [String: String] { raw["retail_prices_per_million_uusd"]?.stringMap ?? [:] }
  public var referenceFetchedAt: String? { raw["reference_fetched_at"]?.stringValue }
  public var priceLockedAtRequest: Bool? { raw["price_locked_at_request"]?.boolValue }
  public var validUntil: String? { raw["valid_until"]?.stringValue }
  public var effectiveFrom: String? { raw["effective_from"]?.stringValue }
  public var expirationDate: String? { raw["expiration_date"]?.stringValue }
  public var stopSellingAt: String? { raw["stop_selling_at"]?.stringValue }
  public var availability: ModelAvailability? {
    guard let a = raw["availability"], let status = a["status"]?.stringValue else { return nil }
    return ModelAvailability(status: status, reason: a["reason"]?.stringValue, checkedAt: a["checked_at"]?.stringValue)
  }
}

public struct TranscriptionTokenLimits: Sendable, Equatable {
  public let input: Int
  public let output: Int
}

/// Complete price for the indicated mode, including any surcharge.
public struct TranscriptionAlternateRate: Sendable, Equatable {
  public let condition: String
  public let referencePerMillionMsUUsd: String
  public let retailPerMillionMsUUsd: String
}

public struct TranscriptionInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var audioFormats: [String] { raw["audio_formats"]?.arrayValue?.compactMap { $0.stringValue } ?? [] }
  public var responseFormats: [String] { raw["response_formats"]?.arrayValue?.compactMap { $0.stringValue } ?? [] }
  public var timestampGranularities: [String] { raw["timestamp_granularities"]?.arrayValue?.compactMap { $0.stringValue } ?? [] }
  public var diarize: Bool { raw["diarize"]?.boolValue == true }
  public var defaultLanguage: String? { raw["default_language"]?.stringValue }
  public var tokenLimits: TranscriptionTokenLimits? {
    guard let limits = raw["token_limits"],
          let input = limits["input"]?.intValue, input > 0,
          let output = limits["output"]?.intValue, output > 0 else { return nil }
    return TranscriptionTokenLimits(input: input, output: output)
  }
  public var alternateRate: TranscriptionAlternateRate? {
    guard let rate = raw["alternate_rate"], let condition = rate["when"]?.stringValue,
          let reference = rate["reference_per_million_ms_uusd"]?.stringValue, isDigits(reference),
          let retail = rate["retail_per_million_ms_uusd"]?.stringValue, isDigits(retail) else { return nil }
    return TranscriptionAlternateRate(condition: condition,
      referencePerMillionMsUUsd: reference, retailPerMillionMsUUsd: retail)
  }
  public var promptAllowed: Bool? { raw["prompt_allowed"]?.boolValue }
  public var maximumKeyterms: Int { raw["maximum_keyterms"]?.intValue ?? 0 }
  public var maximumKeytermCharacters: Int { raw["maximum_keyterm_characters"]?.intValue ?? 0 }
  public var maximumAudioBytes: Int? { raw["maximum_audio_bytes"]?.intValue }
  public var maximumAudioSeconds: Int? { raw["maximum_audio_seconds"]?.intValue }
  public var recommendedSegmentSeconds: Int? {
    guard let seconds = raw["recommended_segment_seconds"]?.intValue, seconds > 0 else { return nil }
    return seconds
  }
}

extension ModelInfo {
  public var audioTranscription: TranscriptionInfo? {
    guard let value = raw["aipay"]?["audio_transcription"], value.objectValue != nil else { return nil }
    return TranscriptionInfo(raw: value)
  }

  public var chatImageOutput: ChatImageOutputInfo? {
    guard let value = raw["aipay"]?["chat_image_output"], value.objectValue != nil else { return nil }
    return ChatImageOutputInfo(raw: value)
  }

  public var imagePricing: ImageEndpointPricing? {
    guard let value = raw["aipay"]?["image_pricing"], value.objectValue != nil else { return nil }
    return ImageEndpointPricing(raw: value)
  }

  public var imageGeneration: ImageGenerationInfo? {
    guard let value = raw["aipay"]?["image_generation"], value.objectValue != nil else { return nil }
    return ImageGenerationInfo(raw: value)
  }
}

public struct GeneratedImage: Sendable {
  /// Opaque data. Never insert SVG into a document as markup.
  public let b64JSON: String
  public let mediaType: String
}

public struct ImageGenerationResult: Sendable {
  public let model: String
  /// Empty on a receipt-only replay.
  public let data: [GeneratedImage]
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let raw: JSONValue
}

public enum MediaError: Error, Sendable {
  case invalidAudio, invalidInput, invalidKeys, invalidResponse
}

private func validBase64(_ value: String, maximum: Int) -> Bool {
  let bytes = value.utf8
  guard !bytes.isEmpty, bytes.count <= maximum, bytes.count % 4 == 0 else { return false }
  var padding = 0
  for byte in bytes {
    switch byte {
    case 61: padding += 1
    case 65...90, 97...122, 48...57, 43, 47: if padding > 0 { return false }
    default: return false
    }
    if padding > 2 { return false }
  }
  return true
}

// Only complete, settled images are returned. Keep the same body cap, receipt checks and
// request keys as the JSON path. A missing final event is an ambiguous result, never a retry.
private func parseImageStream(_ bytes: Data, contentType: String?, model: JSONValue) throws -> JSONValue {
  guard contentType?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
    .lowercased() == "text/event-stream", let text = String(data: bytes, encoding: .utf8)
  else { throw MediaError.invalidResponse }
  // At most ten JSON records, the terminator and a blank line after each.
  let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
    .split(separator: "\n", maxSplits: 23, omittingEmptySubsequences: false)
  guard (5...23).contains(lines.count), lines.count % 2 == 1, lines.last?.isEmpty == true,
    lines[lines.count - 3] == "data: [DONE]",
    stride(from: 1, to: lines.count, by: 2).allSatisfy({ lines[$0].isEmpty })
  else { throw MediaError.invalidResponse }

  let count = (lines.count - 3) / 2
  var images: [JSONValue] = []
  var result: [String: JSONValue] = ["model": model]
  for index in 0..<count {
    try Task.checkCancellation()
    let line = lines[index * 2]
    guard line.hasPrefix("data: "), let event = JSONValue.parse(Data(line.dropFirst(6).utf8)),
      event["model"] == model else { throw MediaError.invalidResponse }
    switch event["type"]?.stringValue {
    case "image_generation.completed":
      guard event["image_index"]?.intValue == index, let created = event["created"],
        index == 0 || created == result["created"],
        let encoded = event["b64_json"], let mediaType = event["media_type"]
      else { throw MediaError.invalidResponse }
      result["created"] = created
      images.append(.object(["b64_json": encoded, "media_type": mediaType]))
    case "image_generation.receipt":
      guard count == 1, event["image_index"] == nil, event["b64_json"] == nil,
        event["media_type"] == nil else { throw MediaError.invalidResponse }
    default:
      throw MediaError.invalidResponse
    }
    if index + 1 == count {
      guard images.isEmpty || event["usage"]?.objectValue != nil else { throw MediaError.invalidResponse }
      result["usage"] = event["usage"]
      result["aipay"] = event["aipay"]
    } else if event["usage"] != nil || event["aipay"] != nil {
      throw MediaError.invalidResponse
    }
  }
  result["data"] = .array(images)
  return .object(result)
}

extension ClientCore {
  func sendMedia(_ path: String, body: Data, keys: RequestKeys) async throws -> AIPayHTTPResponse {
    let id = keys.idempotencyKey
    let replayKey = keys.replayKey
    do {
      let token = try await tokenProvider.accessToken()
      try Task.checkCancellation()
      var headers = ["Authorization": "Bearer \(token)", "Content-Type": "application/json", "Idempotency-Key": id]
      headers["Replay-Key"] = replayKey
      return try await transport.send(AIPayHTTPRequest(method: "POST", url: url(path), headers: headers, body: body))
    } catch {
      throw attachingRequestKeys(error, keys)
    }
  }

  /// Exactly one POST. The API can have settled a request even when reading its body fails.
  fileprivate func postMedia<T: Sendable>(
    _ path: String, payload: [String: JSONValue], idempotencyKey: String?, replayKey: String?,
    limit: Int = 16_908_288, decode: (JSONValue, AIPayReceipt, RequestKeys) throws -> T
  ) async throws -> T {
    try checkBaseURL()
    let id = idempotencyKey ?? AIPayCrypto.randomUUID()
    guard (1...200).contains(id.utf8.count), id.utf8.allSatisfy({ (32...126).contains($0) }),
      id == id.trimmingCharacters(in: .whitespaces) else { throw MediaError.invalidKeys }
    if let replayKey {
      guard (24...200).contains(replayKey.utf8.count), Set(replayKey.utf8).count >= 12,
        replayKey.utf8.allSatisfy({ (33...126).contains($0) }) else { throw MediaError.invalidKeys }
    }
    let keys = RequestKeys(idempotencyKey: id, replayKey: replayKey)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let body = try encoder.encode(payload)
    let response = try await sendMedia(path, body: body, keys: keys)
    guard (200..<300).contains(response.status) else {
      let data = try? await response.collectBody(limit: limit)
      throw errorFromEnvelope(status: response.status, body: data.flatMap(JSONValue.parse), requestKeys: keys)
    }
    do {
      let data = try await response.collectBody(limit: limit)
      let json: JSONValue
      if path == "/v1/images", payload["stream"] == .bool(true), let model = payload["model"] {
        json = try parseImageStream(data, contentType: response.header("Content-Type"), model: model)
      } else {
        guard let value = JSONValue.parse(data) else { throw MediaError.invalidResponse }
        json = value
      }
      guard let block = json["aipay"], json["model"] == payload["model"] else {
        throw MediaError.invalidResponse
      }
      let receipt = AIPayReceipt(json: block)
      guard receipt.currency == "USD", let cost = receipt.costUUsd, isDigits(cost),
        receipt.requestId?.isEmpty == false, receipt.usageEventId?.isEmpty == false
      else { throw MediaError.invalidResponse }
      return try decode(json, receipt, keys)
    } catch {
      // The provider may have run. Keep both recovery keys on cancellation too.
      throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
    }
  }
}
