import Foundation
import XCTest

@testable import AIPay

final class ModelsTests: XCTestCase {
  func testListParsesTheCatalogWithoutTheUsersToken() async throws {
    let transport = MockTransport([{ jsonResponse(200, modelsJSON) }])
    let models = try await makeClient(transport).models.list()
    XCTAssertEqual(models.map(\.id), ["fake/fake-mini", "fake/embed"])
    let chat = models[0]
    XCTAssertTrue(chat.isChat)
    XCTAssertTrue(chat.isAvailable)
    XCTAssertEqual(chat.ownedBy, "fake")
    XCTAssertEqual(chat.pricing.pricesPerMillionUUsd["out_tok"], "600000")
    XCTAssertEqual(chat.pricing.pricingPolicy, "reference_markup_v1")
    XCTAssertEqual(chat.pricing.markupBps, 1200)
    XCTAssertEqual(chat.defaultMaxOutputTokens, 1024)
    XCTAssertEqual(chat.hardMaxOutputTokens, 4096)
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
