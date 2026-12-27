import Foundation

public struct SpeechParams: Sendable {
  public var model: String
  public var input: String
  public var voice: String?
  public var responseFormat: String?
  public var instructions: String?
  public var speed: Double?
  public var streamFormat: String?
  public var outputDelivery: String?
  public var provider: ProviderPrivacy?
  public var user: String?
  public var sessionId: String?
  public var trace: [String: String]?
  public var idempotencyKey: String?

  public init(model: String, input: String, voice: String? = nil, responseFormat: String? = nil) {
    self.model = model
    self.input = input
    self.voice = voice
    self.responseFormat = responseFormat
  }

  func body() throws -> Data {
    var body: [String: JSONValue] = ["model": .string(model), "input": .string(input)]
    body["voice"] = voice.map(JSONValue.string)
    body["response_format"] = responseFormat.map(JSONValue.string)
    body["instructions"] = instructions.map(JSONValue.string)
    body["speed"] = speed.map(JSONValue.number)
    body["stream_format"] = streamFormat.map(JSONValue.string)
    body["output_delivery"] = outputDelivery.map(JSONValue.string)
    body["provider"] = provider?.json
    body["user"] = user.map(JSONValue.string)
    body["session_id"] = sessionId.map(JSONValue.string)
    body["trace"] = trace.map { .object($0.mapValues(JSONValue.string)) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(body)
  }
}

public struct SpeechInfo: Sendable, Equatable {
  public let raw: JSONValue
  public var billing: String? { raw["billing"]?.stringValue }
  public var characterMeter: String? { raw["character_meter"]?.stringValue }
  /// Estimated response bytes per second, used to bound UTF-8 input before dispatch.
  public func responseBytesPerSecond(for format: String) -> Int? {
    raw["response_bytes_per_second"]?[format]?.intValue
  }
  public var maximumInputBytes: Int? { raw["maximum_input_bytes"]?.intValue }
  public var maximumResponseBytes: Int? { raw["maximum_response_bytes"]?.intValue }
  public var maximumInputTokens: Int? { raw["maximum_input_tokens"]?.intValue }
  public var maximumOutputTokens: Int? { raw["maximum_output_tokens"]?.intValue }
  public var pcmSampleRateHz: Int? { raw["pcm_sample_rate_hz"]?.intValue }
  public var responseFormats: [String]? { raw["response_formats"]?.stringArray }
  public var defaultFormat: String? { raw["default_format"]?.stringValue }
  public var voices: [String]? { raw["voices"]?.stringArray }
  public var defaultVoice: String? { raw["default_voice"]?.stringValue }
  public var minimumSpeed: Double? { raw["speed"]?["min"]?.doubleValue }
  public var maximumSpeed: Double? { raw["speed"]?["max"]?.doubleValue }
  public var instructions: Bool? { raw["instructions"]?.boolValue }
  public var replay: String? { raw["replay"]?.stringValue }
}

extension ModelInfo {
  public var speech: SpeechInfo? {
    guard let value = raw["aipay"]?["speech"], value.objectValue != nil else { return nil }
    return SpeechInfo(raw: value)
  }
}

public struct SpeechResult: Sendable {
  public let model: String
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  /// Nil on a receipt-only replay. Save the audio returned on the first request.
  public let audio: Data?
  public let format: String?
  public let contentType: String?
  public let sampleRateHz: Int?
  public var receiptOnly: Bool { audio == nil }
}

extension AIPayClient {
  public struct Speech: Sendable {
    let core: ClientCore

    /// Tell listeners that this is AI-generated audio. Reuse a key only to check the same request.
    public func create(_ params: SpeechParams) async throws -> SpeechResult {
      try core.checkBaseURL()
      let id = params.idempotencyKey ?? AIPayCrypto.randomUUID()
      guard (1...200).contains(id.utf8.count), id.utf8.allSatisfy({ (33...126).contains($0) })
      else { throw MediaError.invalidKeys }
      let keys = RequestKeys(idempotencyKey: id, replayKey: nil)
      let response = try await core.sendMedia("/v1/audio/speech", body: params.body(), keys: keys)
      guard (200..<300).contains(response.status) else {
        let data = try? await response.collectBody(limit: 2 * 1024 * 1024)
        throw errorFromEnvelope(status: response.status, body: data.flatMap(JSONValue.parse), requestKeys: keys)
      }
      do {
        return try await decodeSpeech(response, params, keys)
      } catch {
        throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
      }
    }
  }
}

private let speechTypes = [
  "pcm": "audio/pcm", "mp3": "audio/mpeg", "wav": "audio/wav", "opus": "audio/ogg", "flac": "audio/flac",
]

private func decodeSpeech(
  _ response: AIPayHTTPResponse, _ params: SpeechParams, _ keys: RequestKeys
) async throws -> SpeechResult {
  guard response.status == 200, let type = response.header("content-type")
  else { throw MediaError.invalidResponse }
  let parts = type.lowercased().components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
  let replay = parts.first == "application/json"
  let limit = replay ? 65_536 : 32 * 1024 * 1024
  var length: Int?
  if let raw = response.header("content-length") {
    guard isDigits(raw), let n = Int(raw), (1...limit).contains(n) else { throw MediaError.invalidResponse }
    length = n
  }
  let body = try await response.collectBody(limit: limit)
  guard !body.isEmpty, length == nil || length == body.count || response.header("content-encoding") != nil
  else { throw MediaError.invalidResponse }
  if replay {
    guard let json = JSONValue.parse(body), json["object"] == "aipay.receipt",
      json["model"]?.stringValue == params.model, json["audio"] == nil,
      let info = json["aipay"], info["operation"] == "ai_audio_speech",
      info["replayed"] == true, info["receipt_only"] == true, info["note"]?.stringValue != nil,
      let receipt = generationReceipt(info)
    else { throw MediaError.invalidResponse }
    return SpeechResult(
      model: params.model, aipay: receipt, requestKeys: keys,
      audio: nil, format: nil, contentType: nil, sampleRateHz: nil)
  }
  let format = params.responseFormat ?? "pcm"
  guard let mime = speechTypes[format], parts.first == mime,
    let encoded = response.header("x-aipay-receipt"), (1...16_384).contains(encoded.utf8.count),
    encoded.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
      (97...122).contains($0) || $0 == 45 || $0 == 95 })
  else { throw MediaError.invalidResponse }
  let base = encoded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
  let padding = String(repeating: "=", count: (4 - base.utf8.count % 4) % 4)
  guard let data = Data(base64Encoded: base + padding), let info = JSONValue.parse(data),
    info["operation"] == "ai_audio_speech", info["replayed"] != true, info["receipt_only"] != true,
    let receipt = generationReceipt(info),
    receipt.costUUsd == response.header("x-aipay-cost-uusd"),
    receipt.usageEventId == response.header("x-aipay-usage-event-id")
  else { throw MediaError.invalidResponse }
  var sampleRate: Int?
  if format == "pcm" {
    guard parts.count == 2, parts[1].hasPrefix("rate="), (9...11).contains(parts[1].utf8.count),
      isDigits(String(parts[1].dropFirst(5))), let hz = Int(parts[1].dropFirst(5)),
      (8_000...192_000).contains(hz), body.count % 2 == 0
    else { throw MediaError.invalidResponse }
    sampleRate = hz
  }
  return SpeechResult(
    model: params.model, aipay: receipt, requestKeys: keys,
    audio: body, format: format, contentType: type, sampleRateHz: sampleRate)
}
