import Foundation

public struct SpeechTurn: Sendable, Equatable {
  public var text: String
  public var voice: String?
  public var instructions: String?

  public init(text: String, voice: String? = nil, instructions: String? = nil) {
    self.text = text
    self.voice = voice
    self.instructions = instructions
  }

  var json: JSONValue {
    var fields: [String: JSONValue] = ["text": .string(text)]
    fields["voice"] = voice.map(JSONValue.string)
    fields["instructions"] = instructions.map(JSONValue.string)
    return .object(fields)
  }
}

/// Times are in seconds relative to the start of the audio.
public struct SpeechTimestamp: Sendable, Equatable {
  public let text: String
  public let start: Double
  public let end: Double
}

public struct SpeechTimestamps: Sendable, Equatable {
  public let words: [SpeechTimestamp]
  public let characters: [SpeechTimestamp]
}

public struct SpeechParams: Sendable {
  public var model: String
  public var input: String { didSet { inputTurns = nil } }
  public private(set) var inputTurns: [SpeechTurn]?
  public var timestampGranularities: [String]?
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

  public init(model: String, input: [SpeechTurn], voice: String? = nil, responseFormat: String? = nil) {
    self.init(model: model, input: "", voice: voice, responseFormat: responseFormat)
    self.inputTurns = input
  }

  func body() throws -> Data {
    let value: JSONValue = inputTurns.map { .array($0.map(\.json)) } ?? .string(input)
    var body: [String: JSONValue] = ["model": .string(model), "input": value]
    body["timestamp_granularities"] = timestampGranularities.map { .array($0.map(JSONValue.string)) }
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
  public var defaultTimestampFormat: String? { raw["default_timestamp_format"]?.stringValue }
  public var timestampResponseFormats: [String]? { raw["timestamp_response_formats"]?.stringArray }
  public var voiceRequired: Bool? { raw["voice_required"]?.boolValue }
  public var voices: [String]? { raw["voices"]?.stringArray }
  public var defaultVoice: String? { raw["default_voice"]?.stringValue }
  public var minimumSpeed: Double? { raw["speed"]?["min"]?.doubleValue }
  public var maximumSpeed: Double? { raw["speed"]?["max"]?.doubleValue }
  public var instructions: Bool? { raw["instructions"]?.boolValue }
  public var instructionMeter: String? { raw["instruction_meter"]?.stringValue }
  public var turns: Bool? { raw["turns"]?.boolValue }
  public var streamFormats: [String]? { raw["stream_formats"]?.stringArray }
  public var timestampGranularities: [String]? { raw["timestamp_granularities"]?.stringArray }
  public var maximumTimedAudioBytes: Int? { raw["maximum_timed_audio_bytes"]?.intValue }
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
  public let words: [SpeechTimestamp]
  public let characters: [SpeechTimestamp]
  public var receiptOnly: Bool { audio == nil }
}

/// Whole 16-bit samples for PCM. Encoded formats may split frames across blocks.
public struct SpeechChunk: Sendable {
  public let audio: Data
  public let format: String
  public let contentType: String
  public let sampleRateHz: Int?
}

/// Metadata for a completed transfer. Receipt-only replays do not call the consumer.
public struct SpeechStream: Sendable {
  public let model: String
  public let aipay: AIPayReceipt
  public let requestKeys: RequestKeys
  public let bytesReceived: Int
  public let format: String?
  public let contentType: String?
  public let sampleRateHz: Int?
  public let words: [SpeechTimestamp]
  public let characters: [SpeechTimestamp]
  public var receiptOnly: Bool { bytesReceived == 0 }
}

extension AIPayClient {
  public struct Speech: Sendable {
    let core: ClientCore

    /// Tell listeners that this is AI-generated audio. Reuse a key only to check the same request.
    public func create(_ params: SpeechParams) async throws -> SpeechResult {
      var audio = Data()
      let result = try await receive(params, onTimestamps: nil) { audio.append($0.audio) }
      return SpeechResult(
        model: result.model, aipay: result.aipay, requestKeys: result.requestKeys,
        audio: result.receiptOnly ? nil : audio, format: result.format,
        contentType: result.contentType, sampleRateHz: result.sampleRateHz,
        words: result.words, characters: result.characters)
    }

    /// Play audio as it arrives. Each callback finishes before the next begins.
    /// On interruption discard partial files and check the original key.
    public func stream(
      _ params: SpeechParams, onChunk: @Sendable (SpeechChunk) async throws -> Void
    ) async throws -> SpeechStream {
      try await receive(params, onTimestamps: nil, onChunk: onChunk)
    }

    /// Receive incremental marks as well as the final timeline.
    public func stream(
      _ params: SpeechParams, onTimestamps: @escaping @Sendable (SpeechTimestamps) async throws -> Void,
      onChunk: @Sendable (SpeechChunk) async throws -> Void
    ) async throws -> SpeechStream {
      try await receive(params, onTimestamps: onTimestamps, onChunk: onChunk)
    }

    private func receive(
      _ params: SpeechParams, onTimestamps: (@Sendable (SpeechTimestamps) async throws -> Void)?,
      onChunk: (SpeechChunk) async throws -> Void
    ) async throws -> SpeechStream {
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
        return try await decodeSpeech(response, params, keys, onTimestamps, onChunk)
      } catch let api as AIPayApiError where api.requestKeys?.idempotencyKey == id {
        throw api
      } catch {
        // Cancelling playback after dispatch still needs the original key
        // to check whether the provider completed the request.
        throw AIPayTransportError(phase: .response, status: response.status, underlying: error, requestKeys: keys)
      }
    }
  }
}

private let speechTypes = [
  "pcm": "audio/pcm", "mp3": "audio/mpeg", "wav": "audio/wav", "opus": "audio/ogg", "flac": "audio/flac",
]

private func speechBytes(_ encoded: String?, remaining: Int) throws -> Data {
  guard let encoded, !encoded.isEmpty, encoded.utf8.count <= 4 * ((remaining + 2) / 3)
  else { throw MediaError.invalidResponse }
  let padded = encoded + String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
  guard let bytes = Data(base64Encoded: padded), !bytes.isEmpty, bytes.count <= remaining,
    bytes.base64EncodedString() == padded else { throw MediaError.invalidResponse }
  return bytes
}

private struct SpeechMarks {
  let wanted: Set<String>
  var words: [SpeechTimestamp] = []
  var characters: [SpeechTimestamp] = []

  mutating func read(_ body: JSONValue) throws -> SpeechTimestamps {
    func items(_ unit: String, _ available: Int) throws -> [SpeechTimestamp] {
      guard wanted.contains(unit), let list = body[unit + "s"]?.arrayValue else { return [] }
      guard list.count <= available else { throw MediaError.invalidResponse }
      return list.compactMap { entry in
        guard let text = entry["text"]?.stringValue, let start = entry["start"]?.doubleValue,
          let end = entry["end"]?.doubleValue, start.isFinite, end.isFinite else { return nil }
        return SpeechTimestamp(text: text, start: max(0, start), end: max(0, start, end))
      }
    }
    let available = 131072 - words.count - characters.count
    let w = try items("word", available)
    let c = try items("character", available - w.count)
    words.append(contentsOf: w)
    characters.append(contentsOf: c)
    return SpeechTimestamps(words: w, characters: c)
  }
}

private func decodeSpeech(
  _ response: AIPayHTTPResponse, _ params: SpeechParams, _ keys: RequestKeys,
  _ onTimestamps: (@Sendable (SpeechTimestamps) async throws -> Void)?,
  _ onChunk: (SpeechChunk) async throws -> Void
) async throws -> SpeechStream {
  guard response.status == 200, let wireType = response.header("content-type")
  else { throw MediaError.invalidResponse }
  let mime = wireType.lowercased().components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
  let json = mime == "application/json"
  let sse = mime == "text/event-stream"
  let wanted = Set(params.timestampGranularities ?? [])
  let timed = params.streamFormat != "sse" && !wanted.isEmpty
  let maxAudio = 32 * 1024 * 1024
  let limit = sse ? 64 * 1024 * 1024 : (json ? (timed ? 26 * 1024 * 1024 : 65_536) : maxAudio)
  var length: Int?
  if let raw = response.header("content-length") {
    guard isDigits(raw), let n = Int(raw), (1...limit).contains(n) else { throw MediaError.invalidResponse }
    length = n
  }
  if response.header("content-encoding") != nil { length = nil }
  var aligned: JSONValue?
  var type = wireType
  if json {
    let body = try await response.collectBody(limit: limit)
    guard !body.isEmpty, length == nil || length == body.count, let value = JSONValue.parse(body)
    else { throw MediaError.invalidResponse }
    if value["audio"] == nil {
      guard value["object"] == "aipay.receipt", value["model"]?.stringValue == params.model,
        let info = value["aipay"], info["operation"] == "ai_audio_speech",
        info["replayed"] == true, info["receipt_only"] == true, info["note"]?.stringValue != nil,
        let receipt = generationReceipt(info)
      else { throw MediaError.invalidResponse }
      return SpeechStream(
        model: params.model, aipay: receipt, requestKeys: keys,
        bytesReceived: 0, format: nil, contentType: nil, sampleRateHz: nil, words: [], characters: [])
    }
    guard timed, let media = value["media_type"]?.stringValue, value["object"] == nil,
      (value["error"] ?? .null) == .null else { throw MediaError.invalidResponse }
    aligned = value
    type = media
  } else if sse {
    guard let media = response.header("x-audio-media-type") else { throw MediaError.invalidResponse }
    type = media
  }
  guard sse == (params.streamFormat == "sse"), timed == json else { throw MediaError.invalidResponse }
  let parts = type.lowercased().components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }
  let format = params.responseFormat ?? (!wanted.isEmpty && parts.first == "audio/mpeg" ? "mp3" : "pcm")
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
    guard parts.count == 2 || (parts.count == 3 && parts[2] == "channels=1"),
      parts[1].hasPrefix("rate="), (9...11).contains(parts[1].utf8.count),
      isDigits(String(parts[1].dropFirst(5))), let hz = Int(parts[1].dropFirst(5)),
      (8_000...192_000).contains(hz), json || sse || (length ?? 0) % 2 == 0
    else { throw MediaError.invalidResponse }
    sampleRate = hz
  }
  var marks = SpeechMarks(wanted: wanted)
  var received = 0
  var tail: UInt8?
  func emit(_ block: Data) async throws {
    try Task.checkCancellation()
    guard block.count <= maxAudio - received else { throw MediaError.invalidResponse }
    received += block.count
    if block.isEmpty { return }
    var audio = block
    if let low = tail {
      audio = Data([low])
      audio.append(block)
      tail = nil
    }
    if format == "pcm", audio.count % 2 != 0 { tail = audio.removeLast() }
    if !audio.isEmpty {
      try await onChunk(SpeechChunk(audio: audio, format: format, contentType: type, sampleRateHz: sampleRate))
    }
  }
  if let aligned {
    let bytes = try speechBytes(aligned["audio"]?.stringValue, remaining: 10 * 1024 * 1024)
    let batch = try marks.read(aligned)
    try await onTimestamps?(batch)
    try await emit(bytes)
  } else {
    var wire = 0
    var parser = SSEDataFrameParser()
    var done = false
    func receive(_ frame: String) async throws {
      let payload = frame.trimmingCharacters(in: .whitespacesAndNewlines)
      if payload.isEmpty || payload == "[DONE]" { return }
      guard let event = JSONValue.parse(Data(payload.utf8)), event.objectValue != nil
      else { throw MediaError.invalidResponse }
      if event["type"] == "error" || (event["error"] ?? .null) != .null {
        throw AIPayApiError(
          status: response.status, code: "speech_interrupted",
          message: "Speech was interrupted. Check the receipt with the same Idempotency-Key.",
          requestId: response.header("x-request-id") ?? "", details: [:], requestKeys: keys)
      }
      switch event["type"]?.stringValue {
      case "speech.audio.delta":
        if event["audio"] == "" { return }
        guard !done else { throw MediaError.invalidResponse }
        try await emit(speechBytes(event["audio"]?.stringValue, remaining: maxAudio - received))
      case "speech.timestamps.delta":
        let batch = try marks.read(event)
        if !batch.words.isEmpty || !batch.characters.isEmpty { try await onTimestamps?(batch) }
      case "speech.audio.done":
        guard !done, (event["media_type"]?.stringValue ?? type) == type
        else { throw MediaError.invalidResponse }
        done = true
      default: break
      }
    }
    for try await block in response.body {
      try Task.checkCancellation()
      guard block.count <= (length ?? limit) - wire else { throw MediaError.invalidResponse }
      wire += block.count
      if !sse {
        try await emit(block)
        continue
      }
      for frame in try parser.feed(block) {
        try Task.checkCancellation()
        try await receive(frame)
      }
    }
    if sse && !parser.atEventBoundary {
      for frame in try parser.feed(Data("\n\n".utf8)) { try await receive(frame) }
    }
    guard length == nil || length == wire, !sse || (parser.atEventBoundary && done)
    else { throw MediaError.invalidResponse }
  }
  try Task.checkCancellation()
  guard received > 0, tail == nil else { throw MediaError.invalidResponse }
  return SpeechStream(
    model: params.model, aipay: receipt, requestKeys: keys,
    bytesReceived: received, format: format, contentType: type, sampleRateHz: sampleRate,
    words: marks.words, characters: marks.characters)
}
