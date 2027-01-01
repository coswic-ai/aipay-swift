import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#endif

/// An image at an exact position in the output. Use a public HTTPS URL or an image data URL.
public struct VideoFrameImage: Sendable {
  public enum FrameType: String, Sendable {
    case firstFrame = "first_frame"
    case lastFrame = "last_frame"
  }

  public let url: String
  public let frameType: FrameType

  public init(url: String, frameType: FrameType) {
    self.url = url
    self.frameType = frameType
  }

  var json: JSONValue {
    .object([
      "type": .string("image_url"), "image_url": .object(["url": .string(url)]),
      "frame_type": .string(frameType.rawValue),
    ])
  }
}

/// A visual reference without a fixed position in the output.
public struct VideoReferenceImage: Sendable {
  public let url: String
  public init(url: String) { self.url = url }

  var json: JSONValue {
    .object(["type": .string("image_url"), "image_url": .object(["url": .string(url)])])
  }
}

/// Choose an output from VideoInfo.referenceOutputs for references and VideoInfo.outputs otherwise.
/// Duration is in seconds. Supply frames or references, never both.
public struct VideoParams: Sendable {
  public var model: String
  public var prompt: String
  public var duration: Int
  public var aspectRatio: String
  public var resolution: String
  public var quality: String?
  public var generateAudio: Bool?
  public var user: String?
  public var sessionId: String?
  public var trace: [String: JSONValue]?
  public var seed: Int?
  public var task: String?
  public var frameImages: [VideoFrameImage]?
  public var inputReferences: [VideoReferenceImage]?
  /// Downloadable jobs support .denyCollection only.
  public var provider: ProviderPrivacy?
  public var idempotencyKey: String?

  public init(model: String, prompt: String, duration: Int, aspectRatio: String, resolution: String)
  {
    self.model = model
    self.prompt = prompt
    self.duration = duration
    self.aspectRatio = aspectRatio
    self.resolution = resolution
  }

  func body() throws -> Data {
    try Self.body(
      model: model, prompt: prompt, duration: duration, aspectRatio: aspectRatio,
      resolution: resolution, quality: quality, generateAudio: generateAudio, seed: seed,
      task: task, frameImages: frameImages, inputReferences: inputReferences, provider: provider,
      size: nil, user: user, sessionId: sessionId, trace: trace
    )
  }

  fileprivate static func body(
    model: String, prompt: String, duration: Int?, aspectRatio: String?,
    resolution: String?, quality: String?, generateAudio: Bool?, seed: Int?, task: String?,
    frameImages: [VideoFrameImage]?, inputReferences: [VideoReferenceImage]?,
    provider: ProviderPrivacy?,
    size: String?, user: String?, sessionId: String?, trace: [String: JSONValue]?
  ) throws -> Data {
    guard duration.map({ (1...600).contains($0) }) ?? true,
      provider == nil || provider == .denyCollection,
      (seed ?? 0).magnitude <= 9_007_199_254_740_991
    else { throw MediaError.invalidInput }
    var body: [String: JSONValue] = [
      "model": .string(model), "prompt": .string(prompt),
    ]
    body["duration"] = duration.map { .number(Double($0)) }
    body["aspect_ratio"] = aspectRatio.map(JSONValue.string)
    body["resolution"] = resolution.map(JSONValue.string)
    body["size"] = size.map(JSONValue.string)
    body["user"] = user.map(JSONValue.string)
    body["session_id"] = sessionId.map(JSONValue.string)
    body["trace"] = trace.map(JSONValue.object)
    body["quality"] = quality.map(JSONValue.string)
    body["generate_audio"] = generateAudio.map(JSONValue.bool)
    body["seed"] = seed.map { .number(Double($0)) }
    body["task"] = task.map(JSONValue.string)
    body["frame_images"] = frameImages.map { .array($0.map(\.json)) }
    body["input_references"] = inputReferences.map { .array($0.map(\.json)) }
    body["provider"] = provider?.json
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

public struct VideoInfo: Sendable, Equatable {
  public struct Output: Sendable, Equatable {
    public let raw: JSONValue
    public var resolution: String? { raw["resolution"]?.stringValue }
    public var quality: String? { raw["quality"]?.stringValue }
    public var generateAudio: Bool? { raw["generate_audio"]?.boolValue }
    public var priceKey: String? { raw["price_key"]?.stringValue }
    public var retailPerMillionUUsd: String? { raw["retail_per_million_uusd"]?.stringValue }
    /// Maximum output tokens keyed by duration in seconds. Empty for the time meter.
    public var maxOutputTokensByDuration: [Int: Int] {
      var limits: [Int: Int] = [:]
      for (key, value) in raw["max_output_tokens_by_duration"]?.objectValue ?? [:] {
        if let seconds = Int(key), seconds > 0, String(seconds) == key,
          let limit = value.intValue, limit > 0 {
          limits[seconds] = limit
        }
      }
      return limits
    }
  }
  public let raw: JSONValue
  /// "millisecond" or "token". Preserve unknown units without guessing their price.
  public var quantityUnit: String? { raw["quantity_unit"]?.stringValue }
  public var maximumPromptBytes: Int? { raw["maximum_prompt_bytes"]?.intValue }
  public var maximumMediaBytes: Int? { raw["maximum_media_bytes"]?.intValue }
  public var defaultResolution: String? { raw["default_resolution"]?.stringValue }
  public var defaultDuration: Int? { raw["default_duration"]?.intValue }
  public var defaultGenerateAudio: Bool? { raw["default_generate_audio"]?.boolValue }
  public var supportedDurations: [Int] {
    raw["supported_durations"]?.arrayValue?.compactMap(\.intValue) ?? []
  }
  /// An empty list disables size. With nil, match the tier and ratio exactly.
  public var supportedSizes: [String]? { raw["supported_sizes"]?.stringArray }
  public var supportedAspectRatios: [String] { raw["supported_aspect_ratios"]?.stringArray ?? [] }
  public var seed: Bool? { raw["seed"]?.boolValue }
  public var generateAudioParameter: Bool? { raw["generate_audio_parameter"]?.boolValue }
  public var imageRequired: Bool? { raw["image_required"]?.boolValue }
  public var supportedFrameImages: [String] { raw["supported_frame_images"]?.stringArray ?? [] }
  public var supportsImageReferences: Bool? { raw["supports_image_references"]?.boolValue }
  public var maxReferenceImages: Int? { raw["max_reference_images"]?.intValue }
  public var frameImagePriceUsd: String? { raw["frame_image_price_usd"]?.stringValue }
  public var referenceImagePriceUsd: String? { raw["reference_image_price_usd"]?.stringValue }
  public var referenceOutputs: [Output] {
    raw["reference_outputs"]?.arrayValue?.map { Output(raw: $0) } ?? []
  }
  public var outputs: [Output] { raw["outputs"]?.arrayValue?.map { Output(raw: $0) } ?? [] }
}

extension ModelInfo {
  public var video: VideoInfo? {
    guard let value = raw["aipay"]?["video"], value.objectValue != nil else { return nil }
    return VideoInfo(raw: value)
  }
}

public enum VideoStatus: String, Sendable {
  case pending
  case inProgress = "in_progress"
  case completed, failed, cancelled, expired
}

public struct VideoJob: Sendable, Identifiable {
  public let id: String
  public let status: VideoStatus
  public let model: String
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys?
  public let raw: JSONValue
  public var progress: Double? { raw["progress"]?.doubleValue }
  public var expiresAt: Int? { raw["expires_at"]?.intValue }
  /// Requested or selected duration in seconds.
  public var duration: Int? { raw["duration"]?.intValue }
  /// Actual duration of the finished video in milliseconds.
  public var durationMs: Int? { raw["duration_ms"]?.intValue }
  public var aspectRatio: String? { raw["aspect_ratio"]?.stringValue }
  public var resolution: String? { raw["resolution"]?.stringValue }
  public var quality: String? { raw["quality"]?.stringValue }
  public var generateAudio: Bool? { raw["generate_audio"]?.boolValue }
  public var contentLength: Int? { raw["content_length"]?.intValue }
  public var sha256: String? { raw["sha256"]?.stringValue }
}

private func validVideoId(_ id: String) -> Bool {
  id.utf8.count == 36 && UUID(uuidString: id)?.uuidString.lowercased() == id
}

private func checkVideoResponse(_ response: AIPayHTTPResponse, _ keys: RequestKeys?) async throws {
  if !(200..<300).contains(response.status) {
    let data = try? await response.collectBody(limit: 2 * 1024 * 1024)
    throw errorFromEnvelope(
      status: response.status, body: data.flatMap(JSONValue.parse), requestKeys: keys)
  }
}

private func decodeVideo(
  _ response: AIPayHTTPResponse, keys: RequestKeys? = nil,
  model: String? = nil, id: String? = nil
) async throws -> VideoJob {
  try await checkVideoResponse(response, keys)
  do {
    let data = try await response.collectBody(limit: 2 * 1024 * 1024)
    guard let value = JSONValue.parse(data), value["object"]?.stringValue == "video",
      let jobId = value["id"]?.stringValue, validVideoId(jobId), id == nil || jobId == id,
      let name = value["model"]?.stringValue, !name.isEmpty, model == nil || model == name,
      let text = value["status"]?.stringValue, let status = VideoStatus(rawValue: text),
      (value["created_at"]?.intValue ?? 0) > 0, value["polling_url"]?.stringValue != nil,
      let progress = value["progress"],
      progress == .null || (0...100).contains(progress.doubleValue ?? -1),
      let block = value["aipay"], block["operation"]?.stringValue == "ai_video_generation",
      block["usage_event_id"]?.stringValue == jobId,
      block["request_id"]?.stringValue?.isEmpty == false
    else { throw MediaError.invalidResponse }
    let receipt = AIPayReceipt(json: block)
    if status == .completed || block["cost_uusd"] != nil {
      guard let cost = receipt.costUUsd, isDigits(cost), receipt.currency == "USD" else {
        throw MediaError.invalidResponse
      }
    }
    if status == .completed {
      guard receipt.costUUsd?.contains(where: { $0 != "0" }) == true,
        value["expires_at"] == nil || (value["expires_at"]?.intValue ?? 0) > 0,
        value["duration_ms"] == nil || (value["duration_ms"]?.intValue ?? 0) > 0,
        value["content_type"]?.stringValue == "video/mp4",
        (1...(512 * 1024 * 1024)).contains(value["content_length"]?.intValue ?? 0),
        value["unsigned_urls"]?.stringArray?.count == 1,
        let digest = value["sha256"]?.stringValue, digest.utf8.count == 64,
        digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
      else { throw MediaError.invalidResponse }
    }
    return VideoJob(
      id: jobId, status: status, model: name, aipay: receipt, requestKeys: keys, raw: value)
  } catch {
    throw AIPayTransportError(
      phase: .response, status: response.status, underlying: error, requestKeys: keys)
  }
}

private func digestOfVideo(_ bytes: Data) -> String {
  #if canImport(CryptoKit)
    let hash = CryptoKit.SHA256.hash(data: bytes)
  #else
    let hash = SHA256.hash(Array(bytes))
  #endif
  return hash.map { String(format: "%02x", $0) }.joined()
}

extension AIPayClient {
  public var videos: Videos { Videos(core: core) }

  public struct Videos: Sendable {
    let core: ClientCore

    /// Submit once. Save the idempotency key to recover the same job if the connection fails.
    public func create(_ params: VideoParams) async throws -> VideoJob {
      try await submit(model: params.model, idempotencyKey: params.idempotencyKey, body: params.body)
    }

    /// Choose a size from supportedSizes when listed, or specify resolution and aspectRatio.
    /// Check defaultDuration and defaultGenerateAudio before omitting settings. Audio can cost more.
    /// Save the same idempotency key and arguments for recovery after a lost response.
    public func create(
      model: String, prompt: String, duration: Int? = nil, aspectRatio: String? = nil,
      resolution: String? = nil, quality: String? = nil, generateAudio: Bool? = nil, seed: Int? = nil, task: String? = nil,
      frameImages: [VideoFrameImage]? = nil, inputReferences: [VideoReferenceImage]? = nil,
      provider: ProviderPrivacy? = nil, idempotencyKey: String? = nil,
      size: String? = nil, user: String? = nil, sessionId: String? = nil, trace: [String: JSONValue]? = nil
    ) async throws -> VideoJob {
      try await submit(model: model, idempotencyKey: idempotencyKey) {
        try VideoParams.body(
          model: model, prompt: prompt, duration: duration, aspectRatio: aspectRatio,
          resolution: resolution, quality: quality, generateAudio: generateAudio, seed: seed,
          task: task, frameImages: frameImages, inputReferences: inputReferences, provider: provider,
          size: size, user: user, sessionId: sessionId, trace: trace
        )
      }
    }

    private func submit(
      model: String, idempotencyKey: String?, body: () throws -> Data
    ) async throws -> VideoJob {
      try core.checkBaseURL()
      let key = idempotencyKey ?? AIPayCrypto.randomUUID()
      guard (1...200).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) })
      else { throw MediaError.invalidKeys }
      let keys = RequestKeys(idempotencyKey: key, replayKey: nil)
      let response = try await core.sendMedia("/v1/videos", body: body(), keys: keys)
      return try await decodeVideo(response, keys: keys, model: model)
    }

    private func get(_ id: String, content: Bool) async throws -> AIPayHTTPResponse {
      try core.checkBaseURL()
      guard validVideoId(id) else { throw MediaError.invalidInput }
      let token = try await core.tokenProvider.accessToken()
      try Task.checkCancellation()
      let path = "/v1/videos/\(id)" + (content ? "/content" : "")
      return try await core.transport.send(
        AIPayHTTPRequest(
          method: "GET", url: core.url(path),
          headers: [
            "Authorization": "Bearer \(token)",
            "Accept": content ? "video/mp4" : "application/json",
            "Accept-Encoding": "identity",
          ]))
    }

    public func retrieve(_ id: String) async throws -> VideoJob {
      try await decodeVideo(get(id, content: false), id: id)
    }

    private func read(_ job: VideoJob, write: (Data) throws -> Void) async throws {
      guard job.status == .completed, let size = job.contentLength else {
        throw MediaError.invalidInput
      }
      let response = try await get(job.id, content: true)
      try await checkVideoResponse(response, nil)
      guard response.status == 200,
        response.header("content-type")?.lowercased().split(separator: ";").first == "video/mp4",
        (response.header("content-length") ?? String(size)) == String(size),
        (response.header("content-encoding") ?? "identity").lowercased() == "identity"
      else { throw MediaError.invalidResponse }
      var bytes = 0
      for try await block in response.body {
        try Task.checkCancellation()
        guard block.count <= size - bytes else { throw MediaError.invalidResponse }
        try write(block)
        bytes += block.count
      }
      guard bytes == size else { throw MediaError.invalidResponse }
    }

    public func download(_ id: String) async throws -> Data {
      try await download(retrieve(id))
    }

    public func download(_ job: VideoJob) async throws -> Data {
      var data = Data()
      try await read(job) { data.append($0) }
      guard digestOfVideo(data) == job.sha256 else { throw MediaError.invalidResponse }
      return data
    }

    /// Save next to the destination. Install the file only after it matches the receipt.
    /// This method never replaces an existing destination.
    public func download(_ job: VideoJob, to destination: URL) async throws {
      guard destination.isFileURL else { throw MediaError.invalidInput }
      let temporary = destination.deletingLastPathComponent().appendingPathComponent(
        AIPayCrypto.randomUUID())
      try Data().write(to: temporary, options: .withoutOverwriting)
      defer { try? FileManager.default.removeItem(at: temporary) }
      let file = try FileHandle(forWritingTo: temporary)
      do {
        try await read(job) { try file.write(contentsOf: $0) }
        try file.close()
      } catch {
        try? file.close()
        throw error
      }
      try Task.checkCancellation()
      let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
      guard digestOfVideo(data) == job.sha256 else { throw MediaError.invalidResponse }
      try Task.checkCancellation()
      try FileManager.default.moveItem(at: temporary, to: destination)
    }
  }
}
