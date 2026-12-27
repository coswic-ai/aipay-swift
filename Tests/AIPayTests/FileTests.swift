import Foundation
import XCTest

@testable import AIPay

private let fileId = "file_" + String(repeating: "a", count: 32)
private let nextId = "file_" + String(repeating: "b", count: 32)
private let metadata =
  #"{"id":"\#(fileId)","type":"file","filename":"\#(fileId).pdf","mime_type":"application/pdf","size_bytes":3,"pages":1,"duration_ms":null,"created_at":"2026-12-01T00:00:00.000Z","expires_at":"2026-12-02T00:00:00.000Z","downloadable":false}"#
private let page =
  #"{"data":[\#(metadata)],"first_id":"\#(fileId)","last_id":"\#(fileId)","has_more":true,"cursor":"\#(fileId)"}"#
private let usage = #"{"used_bytes":3,"file_count":1,"limit_bytes":268435456,"limit_files":100,"max_file_bytes":104857600}"#
private let deleted = #"{"id":"\#(fileId)","type":"file_deleted","deletion_pending":true}"#

private func sampleFile(_ bytes: Data = Data([0, 42, 255])) throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("private-" + UUID().uuidString + ".pdf")
  try bytes.write(to: url)
  return url
}

final class FileTests: XCTestCase {
  func testUploadListReadUsageDelete() async throws {
    let url = try sampleFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let transport = MockTransport { request, index in
      XCTAssertEqual(request.header("Authorization"), "Bearer token-abc")
      XCTAssertNil(request.header("Replay-Key"))
      XCTAssertFalse(String(describing: request).contains(fileId))
      if index == 0 {
        XCTAssertEqual(request.header("Idempotency-Key"), "key")
        XCTAssertNil(request.body)
        let temp = try XCTUnwrap(request.uploadFileURL)
        let body = try Data(contentsOf: temp)
        XCTAssertEqual(request.header("Content-Length"), String(body.count))
        XCTAssertTrue(request.header("Content-Type")?.hasPrefix("multipart/form-data; boundary=") == true)
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"purpose\"\r\n\r\nuser_data"))
        XCTAssertTrue(text.contains("name=\"file\"; filename=\"upload\""))
        XCTAssertNotNil(body.range(of: Data([0, 42, 255])))
        XCTAssertFalse(text.contains(url.lastPathComponent))
      } else {
        XCTAssertNil(request.header("Idempotency-Key"))
        XCTAssertNil(request.uploadFileURL)
      }
      return jsonResponse(200, [metadata, page, metadata, usage, deleted][index])
    }
    let client = makeClient(transport)
    let saved = try await client.uploadFile(url, purpose: "user_data", idempotencyKey: "key")
    XCTAssertEqual(saved.id, fileId)
    XCTAssertEqual(saved.requestKeys?.idempotencyKey, "key")
    XCTAssertNil(saved.requestKeys?.replayKey)
    let temp = try XCTUnwrap(transport.requests.first?.uploadFileURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    let list = try await client.listFiles(cursor: nextId, limit: 1)
    XCTAssertEqual(list.cursor, fileId)
    XCTAssertEqual(list.firstId, fileId)
    XCTAssertEqual(list.lastId, fileId)
    XCTAssertTrue(list.hasMore)
    let info = try await client.getFile(fileId)
    XCTAssertEqual(info.mimeType, "application/pdf")
    XCTAssertEqual(info.pages, 1)
    let space = try await client.fileUsage()
    XCTAssertEqual(space.maxFileBytes, 104857600)
    let removal = try await client.deleteFile(fileId)
    XCTAssertTrue(removal.deletionPending)
    XCTAssertEqual(transport.requests.map(\.method), ["POST", "GET", "GET", "GET", "DELETE"])
    let path = "/v1/files"
    XCTAssertEqual(transport.requests.map(\.url.path), [path, path, path + "/" + fileId, path + "/usage", path + "/" + fileId])
    XCTAssertEqual(transport.requests[1].url.query, "cursor=\(nextId)&limit=1")
  }

  func testInvalidHandlesAndMalformedResponse() async throws {
    let url = try sampleFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let wrong = metadata.replacingOccurrences(of: fileId, with: nextId)
    let http = MockTransport([{ jsonResponse(200, wrong) }, { jsonResponse(200, "{}") }])
    let client = makeClient(http)
    _ = await thrownError { try await client.getFile(fileId + "/content") }
    _ = await thrownError { try await client.deleteFile("https://elsewhere.example/") }
    _ = await thrownError { try await client.listFiles(cursor: "..") }
    _ = await thrownError { try await client.listFiles(limit: 1001) }
    _ = await thrownError { try await client.uploadFile(url, purpose: String(repeating: "語", count: 22)) }
    _ = await thrownError { try await client.uploadFile(url, idempotencyKey: "a,b") }
    XCTAssertTrue(http.requests.isEmpty)
    _ = await thrownError { try await client.getFile(fileId) }
    let err = await thrownError { try await client.uploadFile(url, idempotencyKey: "saved") }
    XCTAssertEqual(requestKeysOf(try XCTUnwrap(err))?.idempotencyKey, "saved")
    XCTAssertEqual(http.requests.count, 2)
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(http.requests.last?.uploadFileURL).path))
  }

  func testCancellationRemovesBody() async throws {
    let url = try sampleFile()
    defer { try? FileManager.default.removeItem(at: url) }
    let latch = Latch()
    let http = MockTransport { _, _ in
      await latch.open()
      try await Task.sleep(nanoseconds: 60_000_000_000)
      throw URLError(.timedOut)
    }
    let client = makeClient(http)
    let work = Task { try await client.uploadFile(url, idempotencyKey: "saved") }
    try await within(5) { await latch.wait() }
    work.cancel()
    let err = await thrownError { try await work.value }
    XCTAssertEqual(requestKeysOf(try XCTUnwrap(err))?.idempotencyKey, "saved")
    let temp = try XCTUnwrap(http.requests.first?.uploadFileURL)
    XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    XCTAssertEqual(http.requests.count, 1)
  }

  func testCatalogAndChat() async throws {
    let catalog = modelsJSON.replacingOccurrences(
      of: #""stop_selling_at""#,
      with: #""file_id_input":{"scope":"ai.files.manage","endpoint":"/v1/chat/completions","mime_type":"application/pdf","engine":"native","maximum_files":2,"maximum_file_bytes":10485760,"reservation":"content_estimate","zero_data_retention":false,"max_input_tokens_reserved":120000,"streaming":true},"stop_selling_at""#)
    let transport = MockTransport([{ jsonResponse(200, catalog) }, { jsonResponse(200, completionJSON) }])
    let client = makeClient(transport)
    let rows = try await client.models.list()
    let model = try XCTUnwrap(rows.first { $0.isAvailable && $0.fileIdInput != nil })
    XCTAssertEqual(model.fileIdInput?.scope, "ai.files.manage")
    XCTAssertEqual(model.fileIdInput?.maximumFileBytes, 10485760)
    XCTAssertEqual(model.fileIdInput?.zeroDataRetention, false)
    XCTAssertEqual(model.fileIdInput?.reservation, "content_estimate")
    XCTAssertEqual(model.fileIdInput?.maxInputTokensReserved, 120000)
    XCTAssertNil(model.fileIdInput?.inputTokensReserved)
    XCTAssertNil(rows.last?.fileIdInput)
    let request = ChatParams(model: model.id, messages: [
      .user([.text("Summarize the document."), .storedFile(fileId: fileId)])
    ], maxTokens: 128)
    _ = try await client.chat.completions.create(request)
    let sent = try XCTUnwrap(transport.requests.last?.json)
    let parts = try XCTUnwrap(sent["messages"]?.arrayValue?.first?["content"]?.arrayValue)
    XCTAssertEqual(parts.last, ["type": "file", "file": ["file_id": .string(fileId)]])
  }

  func testURLSessionSendsFixedLengthBody() async throws {
    let size = 262145
    let url = try sampleFile(Data(repeating: 97, count: size))
    defer { try? FileManager.default.removeItem(at: url) }
    let answer = metadata.replacingOccurrences(of: #""size_bytes":3"#, with: #""size_bytes":262145"#)
    let server = try TinyHTTPServer(receiveBody: true) { _ in
      ["HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(answer.utf8.count)\r\nConnection: close\r\n\r\n\(answer)"]
    }
    defer { server.stop() }
    let transport = URLSessionTransport(idleTimeout: 5)
    defer { transport.invalidate() }
    let client = AIPayClient(baseURL: server.url("/"), accessToken: "test", transport: transport)
    let file = try await within(10) { try await client.uploadFile(url, purpose: "user_data") }
    XCTAssertEqual(file.sizeBytes, size)
    XCTAssertEqual(server.requestHeads.count, 1)
    let request = try XCTUnwrap(server.requestHeads.first)
    XCTAssertTrue(request.hasPrefix("POST /v1/files HTTP/1.1\r\n"))
    let chunks = request.components(separatedBy: "\r\n\r\n")
    XCTAssertTrue(chunks.first?.lowercased().contains("content-length:") == true)
    XCTAssertFalse(request.contains(url.lastPathComponent))
    XCTAssertTrue(chunks.last?.hasPrefix(String(repeating: "a", count: size) + "\r\n--") == true)
  }
}
