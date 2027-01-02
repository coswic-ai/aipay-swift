import Foundation
import XCTest

@testable import AIPay

final class ChatImageTests: XCTestCase {
  func testAssistantImageIsReusableAndSettingsAreOnTheWire() async throws {
    let answer = completionJSON.replacingOccurrences(
      of: #""content":"hi""#, with: #""content":null,"images":[{"type":"image_url","image_url":{"url":"data:image/png;base64,AQID"},"index":0}]"#)
    let transport = MockTransport([{ jsonResponse(200, answer) }, { jsonResponse(200, answer) }])
    let client = makeClient(transport)
    var request = basicParams
    request.modalities = ["text", "image"]
    request.imageConfig = ChatImageConfig(
      aspectRatio: "3:2", imageSize: "1K", quality: "high", background: "opaque",
      outputFormat: "webp", outputCompression: 0)
    let first = try await client.chat.completions.create(request)
    let message = try XCTUnwrap(first.choices.first?.message)
    XCTAssertEqual(message.images, [ChatOutputImage(url: "data:image/png;base64,AQID", index: 0)])
    request.messages += [.assistant(replyingWith: message), .user("Use blue")]
    _ = try await client.chat.completions.create(request)
    let wire = try XCTUnwrap(transport.requests.last?.json)
    XCTAssertEqual(wire["image_config"], JSONValue.parse(Data(#"{"aspect_ratio":"3:2","image_size":"1K","quality":"high","background":"opaque","output_format":"webp","output_compression":0}"#.utf8)))
    XCTAssertEqual(wire["modalities"], ["text", "image"])
    let sent = try XCTUnwrap(wire["messages"]?.arrayValue)
    XCTAssertEqual(sent[1]["images"], JSONValue.parse(Data(#"[{"type":"image_url","image_url":{"url":"data:image/png;base64,AQID"},"index":0}]"#.utf8)))
  }

  func testLinkedReferencesAndPdfReaderOnImageTurn() async throws {
    for (engine, label) in [(PdfEngine.cloudflareAI, "cloudflare-ai"), (.native, "native"), (.mistralOCR, "mistral-ocr")] {
      let transport = MockTransport([{ jsonResponse(200, completionJSON) }])
      var request = basicParams
      request.modalities = ["text", "image"]
      request.fileParser = FileParserPlugin(engine: engine)
      request.messages = [.user([
        .text("Illustrate the notes in this style."),
        .imageURL("https://example.org/style.png"),
        .file(fileData: "https://example.org/notes.pdf", filename: "notes.pdf"),
      ])]
      _ = try await makeClient(transport).chat.completions.create(request)
      let wire = try XCTUnwrap(transport.requests.first?.json)
      XCTAssertEqual(wire["modalities"], ["text", "image"])
      XCTAssertEqual(wire["plugins"], [["id":"file-parser","pdf":["engine":.string(label)]]])
      let parts = try XCTUnwrap(wire["messages"]?.arrayValue?.first?["content"]?.arrayValue)
      XCTAssertEqual(parts.count, 3)
      XCTAssertEqual(parts[1], ["type":"image_url","image_url":["url":"https://example.org/style.png"]])
      XCTAssertEqual(parts[2], ["type":"file","file":["filename":"notes.pdf","file_data":"https://example.org/notes.pdf"]])
    }
  }

  func testChatAndImagePricesStaySeparate() async throws {
    let catalog = modelsJSON.replacingOccurrences(
      of: #""hard_max_output_tokens":4096"#, with: #""hard_max_output_tokens":4096,"chat_image_output":{"assistant_images":true,"image_sizes":["1K"],"maximum_images":32,"maximum_stream_line_bytes":41943040,"replay":"receipt_only"},"image_pricing":{"endpoint":"/v1/images","pricing_version":4,"availability":{"status":"available"},"prices_per_million_uusd":{"image_output_token":"12"}},"image_generation":{"billing":"tokens"}"#)
    let transport = MockTransport([{ jsonResponse(200, catalog) }])
    let rows = try await makeClient(transport).models.list()
    let first = try XCTUnwrap(rows.first)
    XCTAssertTrue(first.isChat)
    XCTAssertEqual(first.chatImageOutput?.assistantImages, true)
    XCTAssertEqual(first.chatImageOutput?.imageSizes, ["1K"])
    XCTAssertEqual(first.chatImageOutput?.maximumStreamLineBytes, 41943040)
    XCTAssertEqual(first.imagePricing?.availability?.isAvailable, true)
    XCTAssertEqual(first.imagePricing?.pricesPerMillionUUsd["image_output_token"], "12")
    XCTAssertNil(first.pricing.pricesPerMillionUUsd["image_output_token"])
    XCTAssertNotNil(first.imageGeneration)
  }

  func testStreamCarriesBothImagesAndReceipt() async throws {
    let transport = MockTransport([{
      sseResponse([sseBody([
        chunkFrame(delta: #"{"images":[{"type":"image_url","image_url":{"url":"data:image/png;base64,AQID"},"index":0}],"content":"藍色"}"#),
        receiptFrame(), "[DONE]",
      ])])
    }])
    let stream = try await makeClient(transport).chat.completions.stream(basicParams)
    let (events, error) = await collect(stream)
    XCTAssertNil(error)
    XCTAssertEqual(events.map(\.kind), ["images", "delta", "receipt"])
    guard case .images(let images, let chunk) = events.first else { return XCTFail() }
    XCTAssertEqual(images.first?.index, 0)
    XCTAssertEqual(chunk.choices.first?.delta.images, images)
  }

  func testLargeEventLimitIsPerFrame() throws {
    var parser = SSEDataFrameParser(allowImages: true)
    let prefix = Data("data: {\"images\":[{\"image_url\":{\"url\":\"data:image/png;base64,".utf8)
    let body = Data(repeating: 65, count: SSEDataFrameParser.maxEventBytes)
    XCTAssertTrue(try parser.feed(prefix).isEmpty)
    XCTAssertTrue(try parser.feed(body).isEmpty)
    let frames = try parser.feed(Data("\"}}]}\n\ndata: [DONE]\n\n".utf8))
    XCTAssertEqual(frames.count, 2)
    XCTAssertEqual(frames.last, "[DONE]")
  }
}
