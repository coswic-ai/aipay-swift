import Foundation

/// Available for Chat models that accept stored PDFs.
public struct FileIdInput: Sendable, Equatable {
  public let raw: JSONValue
  public var scope: String? { raw["scope"]?.stringValue }
  public var endpoint: String? { raw["endpoint"]?.stringValue }
  public var mimeType: String? { raw["mime_type"]?.stringValue }
  public var engine: String? { raw["engine"]?.stringValue }
  public var maximumFiles: Int? { raw["maximum_files"]?.intValue }
  public var maximumFileBytes: Int? { raw["maximum_file_bytes"]?.intValue }
  public var reservation: String? { raw["reservation"]?.stringValue }
  public var maxInputTokensReserved: Int? { raw["max_input_tokens_reserved"]?.intValue }
  public var zeroDataRetention: Bool? { raw["zero_data_retention"]?.boolValue }
  public var inputTokensReserved: Int? { raw["input_tokens_reserved"]?.intValue }
  public var streaming: Bool? { raw["streaming"]?.boolValue }
}

private let maximumFileBytes = 104_857_600

func validStoredFileId(_ id: String) -> Bool {
  id.utf8.count == 37 && id.hasPrefix("file_") &&
    id.utf8.dropFirst(5).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}

private func optionalMeasurement(_ value: JSONValue?) throws -> Int? {
  if value == .null { return nil }
  guard let number = value?.intValue, number > 0 else { throw MediaError.invalidResponse }
  return number
}

/// Only metadata is returned. A stored file cannot be downloaded.
public struct StoredFile: Sendable, Identifiable {
  public let id: String
  public let filename: String
  public let mimeType: String
  public let sizeBytes: Int
  public let createdAt: Date
  public let expiresAt: Date
  /// For display and estimates. A PDF with a nil count is still usable.
  public let pages: Int?
  public let durationMs: Int?
  public let requestKeys: RequestKeys?
  public let raw: JSONValue
  public var downloadable: Bool { false }

  fileprivate init(_ data: JSONValue, keys: RequestKeys? = nil, expectedSize: Int? = nil, expectedId: String? = nil) throws {
    guard data["type"]?.stringValue == "file", let value = data["id"]?.stringValue,
      validStoredFileId(value), expectedId == nil || expectedId == value,
      let name = data["filename"]?.stringValue, let mime = data["mime_type"]?.stringValue,
      let bytes = data["size_bytes"]?.intValue, (1...maximumFileBytes).contains(bytes),
      expectedSize == nil || expectedSize == bytes, data["downloadable"]?.boolValue == false,
      let start = data["created_at"]?.stringValue.flatMap(parseISO8601),
      let end = data["expires_at"]?.stringValue.flatMap(parseISO8601), start < end
    else { throw MediaError.invalidResponse }
    id = value
    filename = name
    mimeType = mime
    sizeBytes = bytes
    createdAt = start
    expiresAt = end
    pages = try optionalMeasurement(data["pages"])
    durationMs = try optionalMeasurement(data["duration_ms"])
    requestKeys = keys
    raw = data
  }
}

public struct FileList: Sendable {
  public let data: [StoredFile]
  public let hasMore: Bool
  public let cursor: String?
  public var firstId: String? { data.first?.id }
  public var lastId: String? { data.last?.id }

  fileprivate init(_ response: JSONValue, limit: Int) throws {
    guard let rows = response["data"]?.arrayValue, rows.count <= limit,
      let more = response["has_more"]?.boolValue, !more || !rows.isEmpty
    else { throw MediaError.invalidResponse }
    let files = try rows.map { try StoredFile($0) }
    let next = more ? files.last?.id : nil
    guard response["first_id"] == (files.first.map { .string($0.id) } ?? .null),
      response["last_id"] == (files.last.map { .string($0.id) } ?? .null),
      response["cursor"] == (next.map { .string($0) } ?? .null)
    else { throw MediaError.invalidResponse }
    data = files
    hasMore = more
    cursor = next
  }
}

public struct FileUsage: Sendable {
  public let usedBytes: Int
  public let fileCount: Int
  public let limitBytes: Int
  public let limitFiles: Int
  public let maxFileBytes: Int
}

public struct FileDeleted: Sendable {
  public let id: String
  public let deletionPending: Bool
}

/// URLSession needs a known body size for this endpoint. Assemble a single private
/// multipart file in bounded reads and remove it on success, error or cancellation.
private struct MultipartUpload {
  let url: URL
  let key: RequestKeys
  let headers: [String: String]
  let size: Int

  init(source: URL, purpose: String?, keys: RequestKeys, destination: URL) throws {
    guard source.isFileURL else { throw MediaError.invalidInput }
    let attributes = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard attributes.isRegularFile == true, let bytes = attributes.fileSize,
      (1...maximumFileBytes).contains(bytes)
    else { throw MediaError.invalidInput }
    let boundary = "aipay-" + AIPayCrypto.randomUUID()
    var prefix = "--\(boundary)\r\n"
    if let purpose {
      guard purpose.utf8.count <= 64, !purpose.utf8.contains(13), !purpose.utf8.contains(10)
      else { throw MediaError.invalidInput }
      prefix += "Content-Disposition: form-data; name=\"purpose\"\r\n\r\n\(purpose)\r\n--\(boundary)\r\n"
    }
    prefix += "Content-Disposition: form-data; name=\"file\"; filename=\"upload\"\r\n"
    prefix += "Content-Type: application/octet-stream\r\n\r\n"
    let suffix = "\r\n--\(boundary)--\r\n"
    var fileAttributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
    #if os(iOS)
      fileAttributes[.protectionKey] = FileProtectionType.complete
    #endif
    guard FileManager.default.createFile(
      atPath: destination.path, contents: nil, attributes: fileAttributes
    ) else { throw MediaError.invalidInput }
    let input = try FileHandle(forReadingFrom: source)
    defer { try? input.close() }
    let output = try FileHandle(forWritingTo: destination)
    defer { try? output.close() }
    try output.write(contentsOf: Data(prefix.utf8))
    var remaining = bytes
    while remaining > 0 {
      try Task.checkCancellation()
      guard let chunk = try input.read(upToCount: min(65_536, remaining)), !chunk.isEmpty
      else { throw MediaError.invalidInput }
      try output.write(contentsOf: chunk)
      remaining -= chunk.count
    }
    guard (try input.read(upToCount: 1))?.isEmpty != false else { throw MediaError.invalidInput }
    try output.write(contentsOf: Data(suffix.utf8))
    size = bytes
    url = destination
    key = keys
    headers = [
      "Content-Type": "multipart/form-data; boundary=\(boundary)",
      "Content-Length": String(prefix.utf8.count + bytes + suffix.utf8.count),
      "Idempotency-Key": keys.idempotencyKey,
    ]
  }
}

extension AIPayClient {
  private func filesRequest<T: Sendable>(
    _ method: String, suffix: String = "", upload: MultipartUpload? = nil,
    decode: (JSONValue) throws -> T
  ) async throws -> T {
    try core.checkBaseURL()
    var headers = upload?.headers ?? [:]
    headers["Authorization"] = "Bearer \(try await core.tokenProvider.accessToken())"
    try Task.checkCancellation()
    var request = AIPayHTTPRequest(method: method, url: core.url("/v1/files" + suffix), headers: headers)
    request.uploadFileURL = upload?.url
    let response = try await core.transport.send(request)
    let bytes = try? await response.collectBody(limit: 1_048_576)
    let body = bytes.flatMap(JSONValue.parse)
    guard (200...299).contains(response.status) else {
      throw errorFromEnvelope(status: response.status, body: body, requestKeys: upload?.key)
    }
    do {
      guard let body, response.status == 200 else { throw MediaError.invalidResponse }
      return try decode(body)
    } catch {
      throw AIPayTransportError(
        phase: .response, status: response.status, underlying: error, requestKeys: upload?.key)
    }
  }

  /// Requires ai.files.manage. Save a key before sending and keep the original file unchanged.
  public func uploadFile(
    _ file: URL, purpose: String? = nil, idempotencyKey: String? = nil
  ) async throws -> StoredFile {
    try core.checkBaseURL()
    try Task.checkCancellation()
    let key = idempotencyKey ?? AIPayCrypto.randomUUID()
    guard (1...200).contains(key.utf8.count), key.utf8.allSatisfy({ (32...126).contains($0) && $0 != 44 }),
      key == key.trimmingCharacters(in: .whitespaces)
    else { throw MediaError.invalidKeys }
    let keys = RequestKeys(idempotencyKey: key, replayKey: nil)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "aipay-" + AIPayCrypto.randomUUID(), isDirectory: true)
    do {
      try FileManager.default.createDirectory(
        at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: dir) }
      let upload = try MultipartUpload(
        source: file, purpose: purpose, keys: keys, destination: dir.appendingPathComponent("body"))
      return try await filesRequest("POST", upload: upload) { data in
        try StoredFile(data, keys: keys, expectedSize: upload.size)
      }
    } catch {
      throw attachingRequestKeys(error, keys)
    }
  }

  public func listFiles(cursor: String? = nil, limit: Int? = nil) async throws -> FileList {
    var parts: [String] = []
    if let cursor {
      guard validStoredFileId(cursor) else { throw MediaError.invalidInput }
      parts.append("cursor=" + cursor)
    }
    if let limit {
      guard (1...1000).contains(limit) else { throw MediaError.invalidInput }
      parts.append("limit=\(limit)")
    }
    let query = parts.isEmpty ? "" : "?" + parts.joined(separator: "&")
    return try await filesRequest("GET", suffix: query) { try FileList($0, limit: limit ?? 100) }
  }

  public func getFile(_ id: String) async throws -> StoredFile {
    guard validStoredFileId(id) else { throw MediaError.invalidInput }
    return try await filesRequest("GET", suffix: "/" + id) { try StoredFile($0, expectedId: id) }
  }

  public func fileUsage() async throws -> FileUsage {
    try await filesRequest("GET", suffix: "/usage") { data in
      guard let used = data["used_bytes"]?.intValue, used >= 0,
        let count = data["file_count"]?.intValue, count >= 0,
        let bytes = data["limit_bytes"]?.intValue, bytes > 0,
        let files = data["limit_files"]?.intValue, files > 0,
        let maxBytes = data["max_file_bytes"]?.intValue, maxBytes > 0
      else { throw MediaError.invalidResponse }
      return FileUsage(usedBytes: used, fileCount: count, limitBytes: bytes, limitFiles: files, maxFileBytes: maxBytes)
    }
  }

  /// New references stop working immediately. In-flight requests may finish.
  @discardableResult public func deleteFile(_ id: String) async throws -> FileDeleted {
    guard validStoredFileId(id) else { throw MediaError.invalidInput }
    return try await filesRequest("DELETE", suffix: "/" + id) { data in
      guard data["id"]?.stringValue == id, data["type"]?.stringValue == "file_deleted",
        data["deletion_pending"]?.boolValue == true else { throw MediaError.invalidResponse }
      return FileDeleted(id: id, deletionPending: true)
    }
  }
}
