import Foundation
import XCTest

@testable import AIPay

final class ModelsTests: XCTestCase {
  func testListParsesTheCatalogWithoutTheUsersToken() async throws {
    let quoted = modelsJSON.replacingOccurrences(
      of: #""hard_max_output_tokens":4096"#,
      with: #""hard_max_output_tokens":4096,"extra_output_tokens_reserved":8192,"stream_max_output_tokens":32768,"stream_default_max_output_tokens":16384,"native_pdf_input":{"maximum_files":20},"audio_input":{"maximum_clips":20,"formats":["wav","m4a","webm"]},"video_input":{"chat_part_types":["video_url","input_video"],"youtube":true,"sampling":{"max_fps":24,"processing":["static","agentic"]},"maximum_videos":10,"formats":["mp4","mov","webm"]},"image_input":{"input_tokens_reserved":100000,"maximum_images":100,"maximum_decoded_bytes_per_image":5242880,"reservation":"content_estimate","meter":"prompt_tokens","max_input_tokens_reserved":100000,"estimate":{"small_max_side_pixels":64,"small_image_tokens":175,"tile_side_pixels":2048,"tokens_per_tile":4262,"initial_multiplier":2}}"#)
    let labeled = quoted.replacingOccurrences(
      of: #""capabilities":{"image_limits""#,
      with: #""capabilities":{"assistant_model":{"maximum_characters":512,"selects_route":false},"image_limits""#)
    let transport = MockTransport([{ jsonResponse(200, labeled) }])
    let models = try await makeClient(transport).models.list()
    XCTAssertEqual(models.map(\.id), ["fake/fake-mini", "fake/embed"])
    let chat = models[0]
    XCTAssertEqual(chat.expirationDate, "2027-01-14")
    XCTAssertEqual(chat.stopSellingAt, "2027-01-13T00:00:00.000Z")
    XCTAssertNil(models[1].expirationDate)
    XCTAssertNil(models[1].stopSellingAt)
    XCTAssertTrue(chat.isChat)
    XCTAssertTrue(chat.isAvailable)
    XCTAssertEqual(chat.ownedBy, "fake")
    XCTAssertEqual(chat.pricing.pricesPerMillionUUsd["out_tok"], "600000")
    XCTAssertEqual(chat.pricing.pricingPolicy, "reference_markup_v1")
    XCTAssertEqual(chat.pricing.markupBps, 1200)
    XCTAssertEqual(chat.defaultMaxOutputTokens, 1024)
    XCTAssertEqual(chat.hardMaxOutputTokens, 4096)
    XCTAssertEqual(chat.extraOutputTokensReserved, 8192)
    XCTAssertEqual(chat.streamMaxOutputTokens, 32768)
    XCTAssertEqual(chat.streamDefaultMaxOutputTokens, 16384)
    XCTAssertNil(models[1].streamMaxOutputTokens)
    XCTAssertNil(models[1].streamDefaultMaxOutputTokens)
    XCTAssertEqual(chat.imageInputReservationLimit, 100000)
    XCTAssertEqual(chat.maximumInputImages, 100)
    XCTAssertEqual(chat.originalImageLimits?.patchSizePixels, 32)
    XCTAssertEqual(chat.originalImageLimits?.maximumPatches, 10_000)
    XCTAssertEqual(chat.originalImageLimits?.maximumResizedSidePixels, 6000)
    XCTAssertEqual(chat.originalImageLimits?.overflow, "resize")
    XCTAssertNil(models[1].originalImageLimits)
    XCTAssertEqual(chat.maximumInputImageSidePixels, 8000)
    XCTAssertEqual(chat.maximumAudioClips, 20)
    XCTAssertEqual(chat.maximumNativePDFs, 20)
    XCTAssertEqual(chat.maximumInputVideos, 10)
    XCTAssertEqual(chat.chatVideoPartTypes, ["video_url", "input_video"])
    XCTAssertEqual(chat.capabilities?.assistantModelMaxCharacters, 512)
    XCTAssertNil(models[1].chatVideoPartTypes)
    XCTAssertNil(models[1].capabilities?.assistantModelMaxCharacters)
    XCTAssertTrue(chat.youtubeInput)
    XCTAssertEqual(chat.videoProcessingModes, ["static", "agentic"])
    XCTAssertEqual(chat.maximumVideoFPS, 24)
    XCTAssertFalse(models[1].youtubeInput)
    XCTAssertEqual(chat.audioInputFormats, ["wav", "m4a", "webm"])
    XCTAssertEqual(chat.videoInputFormats, ["mp4", "mov", "webm"])
    XCTAssertNil(models[1].maximumInputImages)
    XCTAssertNil(models[1].maximumAudioClips)
    XCTAssertEqual(chat.imageInputEstimate?.smallImageTokens, 175)
    XCTAssertEqual(chat.imageInputEstimate?.tokensPerTile, 4262)
    XCTAssertEqual(chat.imageInputEstimate?.initialMultiplier, 2)
    XCTAssertNil(models[1].imageInputEstimate)
    XCTAssertEqual(chat.capabilities?.supportsMessages, true)
    XCTAssertEqual(chat.capabilities?.toolChoiceModes, ["auto", "function"])
    XCTAssertEqual(chat.capabilities?.messagesToolChoiceModes, ["auto", "tool"])
    XCTAssertNil(models[1].capabilities?.toolChoiceModes)
    XCTAssertNil(models[1].capabilities?.messagesToolChoiceModes)
    XCTAssertNotEqual(models[1].capabilities?.supportsMessages, true)
    XCTAssertEqual(chat.capabilities?.parameters.tools, true)
    XCTAssertEqual(chat.capabilities?.parameters.parallelToolCalls, false)
    XCTAssertEqual(chat.inputModalities, ["text", "image"])
    let embed = models[1]
    XCTAssertFalse(embed.isChat)
    XCTAssertFalse(embed.isAvailable)
    XCTAssertEqual(embed.availability?.reason, "upstream_down")

    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.method, "GET")
    XCTAssertEqual(request.url.absoluteString, "https://api.aipay.test/v1/models")
    XCTAssertNil(request.header("Authorization"), "the catalog is public: the user's token is never sent")
  }

  func testCacheLastsThirtySecondsAtMost() async throws {
    let clock = TestClock()
    let transport = MockTransport([{ jsonResponse(200, modelsJSON) }])
    let client = makeClient(transport, clock: clock)
    _ = try await client.models.list()
    clock.advance(29)
    _ = try await client.models.list()
    XCTAssertEqual(transport.requests.count, 1)
    clock.advance(2)
    _ = try await client.models.list()
    XCTAssertEqual(transport.requests.count, 2)
  }

  func testCacheEndsAtTheEarliestValidUntil() async throws {
    let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    // valid_until 10 seconds after the start.
    let validUntil = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_800_000_010))
    let json = modelsJSON.replacingOccurrences(
      of: #""currency":"USD","pricing_version":1"#, with: #""currency":"USD","valid_until":"\#(validUntil)","pricing_version":1"#)
    let transport = MockTransport([{ jsonResponse(200, json) }])
    let client = makeClient(transport, clock: clock)
    let models = try await client.models.list()
    XCTAssertEqual(models[0].pricing.validUntil, validUntil)
    clock.advance(9)
    _ = try await client.models.list()
    XCTAssertEqual(transport.requests.count, 1)
    clock.advance(2)
    _ = try await client.models.list()
    XCTAssertEqual(transport.requests.count, 2)
  }

  func testErrorsAreTyped() async throws {
    let transport = MockTransport([{ errorResponse(503, "catalog_unavailable", details: #"{"retryable":true}"#) }])
    let error = await thrownError { try await makeClient(transport).models.list() }
    let providerError = try XCTUnwrap(error as? ProviderError)
    XCTAssertNil(providerError.requestKeys)
    XCTAssertEqual(transport.requests.count, 1, "models.list is not retried automatically")
  }

  func testISO8601WithAndWithoutFractions() {
    XCTAssertEqual(parseISO8601("2027-01-01T00:00:00Z"), Date(timeIntervalSince1970: 1_798_761_600))
    XCTAssertEqual(parseISO8601("2027-01-01T00:00:00.500Z"), Date(timeIntervalSince1970: 1_798_761_600.5))
    XCTAssertNil(parseISO8601("tomorrow"))
  }
}
