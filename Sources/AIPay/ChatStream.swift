import Foundation

/// The events of one streaming chat request, in order (see `ChatStreamEvent`). Iterate it once.
///
/// - The financial final state is the `receipt` event (or `replay`). `[DONE]` alone is only a transport
///   marker: when the server cannot tell the outcome it sends a `usage_unknown` error frame and then
///   `[DONE]`.
/// - An error frame (`{"error": {...}}`) throws the matching `AIPayApiError` (charged and outcome are in
///   its details).
/// - A stream that ends, fails or is cancelled before its receipt throws `StreamTruncatedError`: the
///   outcome is unknown and the request may have been charged. Resend the same payload with
///   `requestKeys` to learn the result; never start over with new keys.
/// - Once the receipt is in hand the charge is booked: a disconnect after it ends the stream normally,
///   and frames after it are ignored.
///
/// Every error carries `requestKeys`.
public struct ChatStream: AsyncSequence, Sendable {
  public typealias Element = ChatStreamEvent

  /// The keys this request was sent with.
  public let requestKeys: RequestKeys
  private let source: Source

  private enum Source: Sendable {
    case events(AsyncThrowingStream<Data, any Error>, Set<String>?, Bool)
    case replay(ChatCompletion)
  }

  init(body: AsyncThrowingStream<Data, any Error>, requestKeys: RequestKeys, candidates: Set<String>? = nil, fixedAudio: Bool = false) {
    self.source = .events(body, candidates, fixedAudio)
    self.requestKeys = requestKeys
  }

  /// A same-key resend of an already-settled streaming request returns one-off JSON instead of SSE: it
  /// becomes a stream with one `replay` event, so one loop handles both.
  init(replay: ChatCompletion, requestKeys: RequestKeys) {
    self.source = .replay(replay)
    self.requestKeys = requestKeys
  }

  public func makeAsyncIterator() -> Iterator {
    switch source {
    case .events(let body, let names, let fixedAudio):
      return Iterator(body: body.makeAsyncIterator(), replay: nil, keys: requestKeys,
        candidates: names, fixedAudio: fixedAudio)
    case .replay(let completion): return Iterator(body: nil, replay: completion, keys: requestKeys)
    }
  }

  public struct Iterator: AsyncIteratorProtocol {
    private var body: AsyncThrowingStream<Data, any Error>.AsyncIterator?
    private var replay: ChatCompletion?
    private let keys: RequestKeys
    private let candidates: Set<String>?
    private var selected: String?
    private let fixedAudio: Bool
    private var parser: SSEDataFrameParser
    private var frames: [String] = []
    private var events: [ChatStreamEvent] = []
    private var sawReceipt = false
    private var finished = false

    init(body: AsyncThrowingStream<Data, any Error>.AsyncIterator?, replay: ChatCompletion?, keys: RequestKeys, candidates: Set<String>? = nil, fixedAudio: Bool = false) {
      self.candidates = candidates
      self.fixedAudio = fixedAudio
      self.parser = SSEDataFrameParser(allowImages: !fixedAudio, fixedAudio: fixedAudio)
      self.body = body
      self.replay = replay
      self.keys = keys
    }

    public mutating func next() async throws -> ChatStreamEvent? {
      while true {
        if !events.isEmpty { return events.removeFirst() }
        if finished { return nil }
        if let completion = replay {
          replay = nil
          finished = true
          return .replay(completion)
        }
        if !frames.isEmpty {
          let frame = frames.removeFirst()
          try handle(frame)
          continue
        }
        guard var iterator = body else {
          finished = true
          return nil
        }
        let chunk: Data?
        do {
          chunk = try await iterator.next()
          body = iterator
        } catch {
          body = nil
          try end(transportFailure: error)
          return nil
        }
        guard let chunk else {
          body = nil
          // A cancelled reader sees the body end early: that is a cut, not the end of the stream.
          try end(transportFailure: Task.isCancelled ? CancellationError() : nil)
          return nil
        }
        do {
          frames = try parser.feed(chunk)
        } catch {
          body = nil
          try end(transportFailure: error)
          return nil
        }
      }
    }

    /// The body ended (or failed): fine after the receipt, otherwise the outcome is unknown.
    private mutating func end(transportFailure: (any Error)?) throws {
      finished = true
      frames.removeAll()
      if sawReceipt { return }
      if let transportFailure {
        throw StreamTruncatedError(
          "stream transport failed before receipt/[DONE]; outcome unknown — retry with the same keys to learn the result (\(transportFailure))",
          requestKeys: keys, underlying: transportFailure)
      }
      throw StreamTruncatedError(
        "stream ended before receipt/[DONE]; outcome unknown — retry with the same keys to learn the result",
        requestKeys: keys)
    }

    private mutating func handle(_ frame: String) throws {
      if sawReceipt {
        // The receipt is the financial final state; nothing after it changes the outcome.
        if frame == "[DONE]" {
          finished = true
          frames.removeAll()
        }
        return
      }
      if frame == "[DONE]" {
        // A transport marker, not a financial final state.
        try end(transportFailure: nil)
        return
      }
      guard let json = JSONValue.parse(Data(frame.utf8)), json.objectValue != nil else {
        finished = true
        frames.removeAll()
        throw StreamTruncatedError("malformed SSE frame (protocol corruption)", requestKeys: keys)
      }
      if frame.utf8.count > SSEDataFrameParser.maxEventBytes {
        let delta = json["choices"]?.arrayValue?.first?["delta"]
        let bytes = delta?["audio"]?["data"]?.stringValue?.utf8.count ?? 0
        let mp3 = fixedAudio && bytes <= SSEDataFrameParser.maxAudioData
          && frame.utf8.count - bytes <= SSEDataFrameParser.maxEventBytes
        let images = !fixedAudio && delta?["images"]?.arrayValue?.isEmpty == false
        if !mp3 && !images {
          finished = true
          frames.removeAll()
          throw StreamTruncatedError("Oversized non-media chat event", requestKeys: keys)
        }
      }
      // An error frame, when `error` is truthy as the TypeScript SDK reads it.
      if let error = json["error"], error.isTruthy {
        finished = true
        frames.removeAll()
        throw errorFromEnvelope(status: 200, body: json, requestKeys: keys)
      }
      if let candidates {
        guard let name = json["model"]?.stringValue, candidates.contains(name),
          (selected ?? name) == name, (json["aipay"]?["model"]?.stringValue ?? name) == name
        else {
          finished = true
          frames.removeAll()
          throw StreamTruncatedError("Inconsistent model in the routed Chat stream", requestKeys: keys)
        }
        selected = name
      }
      if let usage = json["usage"], usage.objectValue != nil, let aipay = json["aipay"], aipay.objectValue != nil {
        // The receipt frame: settlement is committed, the outcome is known.
        sawReceipt = true
        let finishReason = json["choices"]?.arrayValue?.first?["finish_reason"]?.stringValue
        events.append(.receipt(usage: ChatUsage(json: usage, created: json["created"]?.intValue), aipay: AIPayReceipt(json: aipay), finishReason: finishReason))
        return
      }
      let chunk = ChatChunk(json: json)
      guard let choice = chunk.choices.first else { return }
      let delta = choice.delta
      let reasoning = delta.reasoning.flatMap { $0.isEmpty ? nil : $0 }
      let details = delta.reasoningDetails.flatMap { $0.isEmpty ? nil : $0 }
      if reasoning != nil || details != nil {
        events.append(.reasoning(reasoning, details: details, chunk: chunk))
      }
      if let audio = delta.audio { events.append(.audio(audio, chunk: chunk)) }
      if let images = delta.images, !images.isEmpty { events.append(.images(images, chunk: chunk)) }
      if let links = delta.annotations, !links.isEmpty || !chunk.fileAnnotations.isEmpty {
        events.append(.annotations(links, chunk: chunk))
      }
      if let toolCalls = delta.toolCalls, !toolCalls.isEmpty { events.append(.toolCalls(toolCalls, chunk: chunk)) }
      if let refusal = delta.refusal, !refusal.isEmpty { events.append(.refusal(refusal, chunk: chunk)) }
      if let content = delta.content, !content.isEmpty { events.append(.delta(content, chunk: chunk)) }
      if let logprobs = choice.logprobs { events.append(.logprobs(logprobs, chunk: chunk)) }
    }
  }
}
