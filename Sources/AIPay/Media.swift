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
      responseFormat: String? = nil, idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil
    ) async throws -> TranscriptionResult {
      guard validBase64(inputAudio.data, maximum: 24_000_000) else { throw MediaError.invalidAudio }
      var payload: [String: JSONValue] = [
        "model": .string(model),
        "input_audio": ["format": .string(inputAudio.format), "data": .string(inputAudio.data)],
      ]
      payload["provider"] = provider?.json
      payload["language"] = language.map(JSONValue.string)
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
      provider: ProviderPrivacy? = nil
    ) async throws -> EmbeddingBatchResult {
      guard !inputs.isEmpty, !inputs.contains(where: \.isEmpty),
        inputType == nil || inputType == "query" || inputType == "document"
      else { throw MediaError.invalidInput }
      return try await indexed(
        model: model, input: .array(inputs.map(JSONValue.string)), counts: inputs.map { _ in 1 },
        dimensions: dimensions, inputType: inputType, idempotencyKey: idempotencyKey, replayKey: replayKey, provider: provider)
    }

    /// Embed each document together. The output has the same document and chunk positions.
    public func createGrouped(
      model: String, documents: [[String]], dimensions: Int? = nil,
      idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil
    ) async throws -> EmbeddingGroupedResult {
      guard !documents.isEmpty, documents.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isEmpty) })
      else { throw MediaError.invalidInput }
      let batch = try await indexed(
        model: model, input: .array(documents.map { .array($0.map(JSONValue.string)) }),
        counts: documents.map(\.count), dimensions: dimensions, inputType: "document",
        idempotencyKey: idempotencyKey, replayKey: replayKey, provider: provider)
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
      idempotencyKey: String?, replayKey: String?, provider: ProviderPrivacy?
    ) async throws -> EmbeddingBatchResult {
      if let dimensions, !(1...16_384).contains(dimensions) { throw MediaError.invalidInput }
      var payload: [String: JSONValue] = [
        "model": .string(model), "input": input, "encoding_format": "base64",
      ]
      payload["provider"] = provider?.json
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
      replayKey: String? = nil, inputType: String? = nil, provider: ProviderPrivacy? = nil
    ) async throws -> EmbeddingResult {
      guard !input.isEmpty, input.utf8.count <= 32_768, encodingFormat == nil || encodingFormat == "float",
        inputType == nil || inputType == "document" || inputType == "query"
      else { throw MediaError.invalidInput }
      var payload: [String: JSONValue] = ["model": .string(model), "input": .string(input)]
      payload["encoding_format"] = encodingFormat.map(JSONValue.string)
      payload["provider"] = provider?.json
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
      model: String, prompt: String, n: Int? = nil, aspectRatio: String? = nil, outputFormat: String? = nil,
      idempotencyKey: String? = nil, replayKey: String? = nil,
      provider: ProviderPrivacy? = nil,
      inputReferences: [ImageReference]? = nil, resolution: String? = nil, size: String? = nil,
      background: String? = nil, seed: Int? = nil, responseFormat: String? = nil,
      user: String? = nil, quality: String? = nil, style: String? = nil,
      moderation: String? = nil, outputCompression: Int? = nil, stream: Bool? = nil,
      requireParameters: Bool? = nil, imageEditDetails: [ImageEditDetail]? = nil
    ) async throws -> ImageGenerationResult {
      guard !prompt.isEmpty, prompt.utf8.count <= 16_384, (1...10).contains(n ?? 1)
      else { throw MediaError.invalidInput }
      var payload: [String: JSONValue] = ["model": .string(model), "prompt": .string(prompt)]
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
  public var minimumPixels: Int? { raw["minimum_pixels"]?.intValue }
  public var maximumPixels: Int? { raw["maximum_pixels"]?.intValue }
  public var defaultOutputFormat: String? { raw["default_output_format"]?.stringValue }
  public func maximumImagesAtAutomaticSize(format: String) -> Int? {
    raw["automatic_size_maximum_images_by_format"]?[format]?.intValue
  }
}

public struct ImageGenerationInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var billing: String? { raw["billing"]?.stringValue }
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

extension ModelInfo {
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
      guard let json = JSONValue.parse(data), let block = json["aipay"], json["model"] == payload["model"]
      else { throw MediaError.invalidResponse }
      let receipt = AIPayReceipt(json: block)
      guard receipt.currency == "USD", let cost = receipt.costUUsd, isDigits(cost),
        receipt.requestId?.isEmpty == false, receipt.usageEventId?.isEmpty == false
      else { throw MediaError.invalidResponse }
      return try decode(json, receipt, keys)
    } catch {
      throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
    }
  }
}
