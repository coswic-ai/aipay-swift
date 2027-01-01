import Foundation
import XCTest

@testable import AIPay

private let id = "c5ef61b0-387e-42fb-968f-69304ff0182f"
private let bytes = Data("abc".utf8)
private let hash = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
private let start =
  #"{"object":"video","id":"\#(id)","model":"studio/job","created_at":1,"status":"pending","progress":null,"polling_url":"https://never.invalid","aipay":{"operation":"ai_video_generation","usage_event_id":"\#(id)","request_id":"req"}}"#
private let done =
  #"{"object":"video","id":"\#(id)","model":"studio/job","created_at":1,"status":"completed","progress":100,"polling_url":"https://never.invalid","unsigned_urls":["https://never.invalid/unsafe"],"content_length":3,"content_type":"video/mp4","duration_ms":5000,"expires_at":1234567890,"sha256":"\#(hash)","aipay":{"operation":"ai_video_generation","usage_event_id":"\#(id)","request_id":"req","currency":"USD","cost_uusd":"12"}}"#
private let expected =
  #"{"model":"studio/job","prompt":" 嗨 ","duration":5,"aspect_ratio":"16:9","resolution":"720p","quality":"high","generate_audio":false,"seed":0,"task":"generate","provider":{"data_collection":"deny"}}"#

private func content(_ value: Data = bytes) -> AIPayHTTPResponse {
  AIPayHTTPResponse(
    status: 200, headers: ["Content-Type": "video/mp4", "Content-Length": "3"],
    body: bodyStream([value.prefix(1), value.dropFirst()]))
}

private func params() -> VideoParams {
  var p = VideoParams(
    model: "studio/job", prompt: " 嗨 ", duration: 5, aspectRatio: "16:9", resolution: "720p")
  p.quality = "high"
  p.generateAudio = false
  p.seed = 0
  p.task = "generate"
  p.provider = .denyCollection
  p.idempotencyKey = "original"
  return p
}

final class VideoTests: XCTestCase {
  func testModelDefaultsAreChosenByTheServer() async throws {
    let selected = start.replacingOccurrences(of: #""object":"video""#, with: #""duration":4,"aspect_ratio":"16:9","resolution":"1080p","quality":"low","generate_audio":false,"object":"video""#)
    let http = MockTransport([{ jsonResponse(202, selected) }, { jsonResponse(202, start) }])
    let videos = makeClient(http).videos
    let job = try await videos.create(model: "studio/job", prompt: "pan")
    let body = try XCTUnwrap(JSONValue.parse(try XCTUnwrap(http.requests.first?.body)))
    XCTAssertEqual(body, ["model": "studio/job", "prompt": "pan"])
    XCTAssertEqual(job.duration, 4)
    XCTAssertNil(job.durationMs)
    XCTAssertEqual(job.aspectRatio, "16:9")
    XCTAssertEqual(job.resolution, "1080p")
    XCTAssertEqual(job.quality, "low")
    XCTAssertEqual(job.generateAudio, false)
    let info = VideoInfo(raw: ["default_resolution": "1080p", "default_duration": 4, "default_generate_audio": false])
    XCTAssertEqual(info.defaultResolution, "1080p")
    XCTAssertEqual(info.defaultDuration, 4)
    XCTAssertNil(info.supportedSizes)
    XCTAssertNil(VideoInfo(raw: ["supported_sizes": .null]).supportedSizes)
    XCTAssertEqual(VideoInfo(raw: ["supported_sizes": []]).supportedSizes, [])
    XCTAssertEqual(VideoInfo(raw: ["supported_sizes": ["854x480"]]).supportedSizes, ["854x480"])
    XCTAssertEqual(info.defaultGenerateAudio, false)
    let explicit = try await videos.create(
      model: "studio/job", prompt: " 嗨 ", duration: 5, aspectRatio: "16:9", resolution: "720p",
      quality: "high", generateAudio: false, seed: 0, task: "generate", provider: .denyCollection,
      idempotencyKey: "original"
    )
    XCTAssertNil(explicit.duration)
    XCTAssertEqual(explicit.requestKeys?.idempotencyKey, "original")
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(http.requests.last?.body)), JSONValue.parse(Data(expected.utf8)))
    do {
      _ = try await videos.create(model: "studio/job", prompt: "pan", duration: 0)
      XCTFail("Explicit zero is not an omitted duration")
    } catch { XCTAssertEqual(http.requests.count, 2) }
  }

  func testExactVideoSizeAndLocalMetadata() async throws {
    let http = MockTransport([{ jsonResponse(202, start) }])
    _ = try await makeClient(http).videos.create(
      model: "studio/job", prompt: "pan", size: "1280x720",
      user: "u", sessionId: "local", trace: ["trace_id":"marker"])
    XCTAssertEqual(http.requests.first?.json, ["model":"studio/job","prompt":"pan","size":"1280x720","user":"u","session_id":"local","trace":["trace_id":"marker"]])
  }

  func testFramesAndReferences() async throws {
    let http = MockTransport([{ jsonResponse(202, start) }, { jsonResponse(202, start) }])
    let client = makeClient(http)
    var framed = params()
    framed.user = "owner"
    framed.sessionId = "frames"
    framed.trace = ["trace_id": "framed-request"]
    framed.frameImages = [
      VideoFrameImage(url: "https://cdn.example.org/a?x=1&b=2", frameType: .firstFrame),
      VideoFrameImage(url: "data:image/png;base64,AA==", frameType: .lastFrame),
    ]
    var reference = params()
    reference.inputReferences = [VideoReferenceImage(url: "https://cdn.example.org/b.png")]
    reference.idempotencyKey = "another"
    _ = try await client.videos.create(framed)
    _ = try await client.videos.create(reference)
    XCTAssertEqual(http.requests.count, 2)
    let body = try XCTUnwrap(JSONValue.parse(try XCTUnwrap(http.requests.first?.body)))
    XCTAssertEqual(body["user"], "owner")
    XCTAssertEqual(body["session_id"], "frames")
    XCTAssertEqual(body["trace"], ["trace_id": "framed-request"])
    XCTAssertNil(body["input_references"])
    XCTAssertEqual(
      body["frame_images"],
      JSONValue.parse(Data(#"[{"type":"image_url","image_url":{"url":"https://cdn.example.org/a?x=1&b=2"},"frame_type":"first_frame"},{"type":"image_url","image_url":{"url":"data:image/png;base64,AA=="},"frame_type":"last_frame"}]"#.utf8))
    )
    let other = try XCTUnwrap(JSONValue.parse(try XCTUnwrap(http.requests.last?.body)))
    XCTAssertNil(other["frame_images"])
    XCTAssertEqual(
      other["input_references"],
      JSONValue.parse(Data(#"[{"type":"image_url","image_url":{"url":"https://cdn.example.org/b.png"}}]"#.utf8))
    )
  }

  func testImageOptionsFromVideoMenu() throws {
    let raw = try XCTUnwrap(JSONValue.parse(Data(#"{"image_required":false,"supported_frame_images":["first_frame"],"max_reference_images":2,"supports_image_references":true,"frame_image_price_usd":"0","reference_image_price_usd":"0.04","reference_outputs":[{"price_key":"ref"}]}"#.utf8)))
    let menu = VideoInfo(raw: raw)
    XCTAssertEqual(menu.imageRequired, false)
    XCTAssertEqual(menu.supportedFrameImages, ["first_frame"])
    XCTAssertEqual(menu.supportsImageReferences, true)
    XCTAssertEqual(menu.maxReferenceImages, 2)
    XCTAssertEqual(menu.frameImagePriceUsd, "0")
    XCTAssertEqual(menu.referenceImagePriceUsd, "0.04")
    XCTAssertEqual(menu.referenceOutputs.first?.priceKey, "ref")
  }

  func testSubmissionAndContent() async throws {
    let http = MockTransport([
      { jsonResponse(202, start) }, { jsonResponse(200, done) }, { content() },
    ])
    let client = makeClient(http, options: .init(autoReplayKey: true))
    let v = try await client.videos.create(params())
    XCTAssertEqual(v.id, id)
    XCTAssertEqual(v.status, .pending)
    XCTAssertNil(v.aipay.costUUsd)
    XCTAssertEqual(v.requestKeys?.idempotencyKey, "original")
    let sent = try XCTUnwrap(http.requests.first)
    XCTAssertEqual(JSONValue.parse(try XCTUnwrap(sent.body)), JSONValue.parse(Data(expected.utf8)))
    XCTAssertEqual(sent.headers["Idempotency-Key"], "original")
    XCTAssertNil(sent.headers["Replay-Key"])
    let ready = try await client.videos.retrieve(id)
    XCTAssertEqual(ready.status, .completed)
    XCTAssertEqual(ready.aipay.costUUsd, "12")
    let video = try await client.videos.download(ready)
    XCTAssertEqual(video, bytes)
    XCTAssertEqual(http.requests.map(\.method), ["POST", "GET", "GET"])
    XCTAssertEqual(
      http.requests.map(\.url.path), ["/v1/videos", "/v1/videos/\(id)", "/v1/videos/\(id)/content"])
    for request in http.requests {
      XCTAssertEqual(request.headers["Authorization"], "Bearer token-abc")
      XCTAssertEqual(request.url.host, "api.aipay.test")
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try await client.videos.download(ready, to: url)
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    do {
      try await client.videos.download(ready, to: url)
      XCTFail("must not overwrite")
    } catch { XCTAssertEqual(try Data(contentsOf: url), bytes) }
  }

  func testOptionalDurationAndExpiry() async throws {
    let direct = done.replacingOccurrences(of: #""duration_ms":5000,"expires_at":1234567890,"#, with: "")
    let http = MockTransport([{ jsonResponse(200, direct) }, { content(Data("abc".utf8)) }])
    let videos = makeClient(http).videos
    let job = try await videos.retrieve(id)
    XCTAssertNil(job.expiresAt)
    XCTAssertNil(job.durationMs)
    let bytes = try await videos.download(job)
    XCTAssertEqual(bytes, Data("abc".utf8))
    for invalid in [done.replacingOccurrences(of: "1234567890", with: "null"),
      done.replacingOccurrences(of: "5000", with: "0")] {
      let bad = MockTransport([{ jsonResponse(200, invalid) }])
      do {
        _ = try await makeClient(bad).videos.retrieve(id)
        XCTFail("malformed time")
      } catch { XCTAssertEqual(bad.requests.count, 1) }
    }
  }

  func testRefuseForeignIdMissingReceiptAndCorruptMedia() async throws {
    let http = MockTransport([{ jsonResponse(200, done) }, { content(Data("bad".utf8)) }])
    let client = makeClient(http)
    do {
      _ = try await client.videos.retrieve("https://never.invalid")
      XCTFail("expected invalid job id")
    } catch { XCTAssertTrue(http.requests.isEmpty) }
    do {
      _ = try await client.videos.download(id)
      XCTFail("changed file")
    } catch { XCTAssertEqual(http.requests.count, 2) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let bad = MockTransport([{ jsonResponse(200, done) }, { content(Data("ab".utf8)) }])
    let other = makeClient(bad)
    let ready = try await other.videos.retrieve(id)
    do {
      try await other.videos.download(ready, to: url)
      XCTFail("truncated file")
    } catch { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
    let noCost = done.replacingOccurrences(of: "cost_uusd", with: "wrong")
    let lost = MockTransport([{ jsonResponse(202, noCost) }])
    do {
      _ = try await makeClient(lost).videos.create(params())
      XCTFail("missing receipt")
    } catch { XCTAssertEqual(requestKeysOf(error)?.idempotencyKey, "original") }
    XCTAssertEqual(lost.requests.count, 1)
  }

  func testOutputInfoAndEarlyRejection() async throws {
    let info = VideoInfo(raw: [
      "supported_durations": [5], "outputs": [["resolution": "720p", "generate_audio": false]],
    ])
    XCTAssertEqual(info.supportedDurations, [5])
    XCTAssertEqual(info.outputs.first?.generateAudio, false)
    XCTAssertTrue(info.outputs[0].maxOutputTokensByDuration.isEmpty)
    XCTAssertNil(info.quantityUnit)
    let token = VideoInfo(raw: [
      "quantity_unit": "token",
      "outputs": [["max_output_tokens_by_duration": ["5": 50639, "10": 100859, "-1": 5, "05": 9]]],
    ])
    XCTAssertEqual(token.quantityUnit, "token")
    XCTAssertEqual(token.outputs[0].maxOutputTokensByDuration, [5: 50639, 10: 100859])
    XCTAssertEqual(VideoInfo(raw: ["quantity_unit": "future"]).quantityUnit, "future")
    var unsafe = params()
    unsafe.provider = .zeroDataRetention
    XCTAssertThrowsError(try unsafe.body())
    unsafe.provider = nil
    unsafe.seed = Int.max
    XCTAssertThrowsError(try unsafe.body())
  }
}
