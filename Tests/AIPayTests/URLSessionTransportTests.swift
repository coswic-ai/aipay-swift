import Foundation
import XCTest

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import AIPay

/// A small HTTP/1.1 server on 127.0.0.1 for the transport tests: one connection at a time; `respond`
/// gets the request head and returns the raw response, or nil to hold the connection without answering.
final class TinyHTTPServer: @unchecked Sendable {
  private(set) var port: UInt16 = 0
  private let listener: Int32
  private let receiveBody: Bool
  private let respond: @Sendable (String) -> [String]?
  private let lock = NSLock()
  private var held: [Int32] = []
  private var heads: [String] = []

  init(receiveBody: Bool = false, respond: @escaping @Sendable (String) -> [String]?) throws {
    self.receiveBody = receiveBody
    self.respond = respond
    #if canImport(Glibc)
      listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
      listener = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    guard listener >= 0 else { throw URLError(.cannotConnectToHost) }
    var address = sockaddr_in()
    #if canImport(Darwin)
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    #endif
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0, listen(listener, 8) == 0 else { throw URLError(.cannotConnectToHost) }
    var actual = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &actual) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
    }
    port = UInt16(bigEndian: actual.sin_port)
    let listener = self.listener
    Thread.detachNewThread { [self] in
      while true {
        let client = accept(listener, nil, nil)
        if client < 0 { return }
        serve(client)
      }
    }
  }

  var requestHeads: [String] {
    lock.lock()
    defer { lock.unlock() }
    return heads
  }

  func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

  private func serve(_ client: Int32) {
    var received = [UInt8]()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !received.containsHeadEnd {
      let count = read(client, &buffer, buffer.count)
      if count <= 0 {
        close(client)
        return
      }
      received.append(contentsOf: buffer[0..<count])
    }
    if receiveBody {
      let header = String(decoding: received, as: UTF8.self)
        .components(separatedBy: "\r\n\r\n")[0].lowercased()
      let field = header.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
      guard let length = field.flatMap({ Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) }),
        (1...1_048_576).contains(length), !header.contains("transfer-encoding:")
      else { close(client); return }
      if header.contains("expect: 100-continue") {
        let reply = Array("HTTP/1.1 100 Continue\r\n\r\n".utf8)
        _ = reply.withUnsafeBytes { write(client, $0.baseAddress, reply.count) }
      }
      while received.count < header.utf8.count + 4 + length {
        let count = read(client, &buffer, buffer.count)
        if count <= 0 { close(client); return }
        received.append(contentsOf: buffer.prefix(count))
      }
    }
    let head = String(decoding: received, as: UTF8.self)
    lock.lock()
    heads.append(head)
    lock.unlock()
    guard let parts = respond(head) else {
      lock.lock()
      held.append(client)
      lock.unlock()
      return
    }
    for part in parts {
      let bytes = Array(part.utf8)
      _ = bytes.withUnsafeBytes { write(client, $0.baseAddress, bytes.count) }
      usleep(20_000)
    }
    close(client)
  }

  func stop() {
    lock.lock()
    let all = held
    held = []
    lock.unlock()
    for client in all { close(client) }
    shutdown(listener, Int32(SHUT_RDWR))
    close(listener)
  }
}

extension Array where Element == UInt8 {
  fileprivate var containsHeadEnd: Bool {
    guard count >= 4 else { return false }
    for index in 0...(count - 4) where self[index] == 13 && self[index + 1] == 10 && self[index + 2] == 13 && self[index + 3] == 10 {
      return true
    }
    return false
  }
}

/// The error `within` throws when its body did not finish in time.
struct TimedOut: Error {}

/// Resumes one continuation once: the first result wins.
private final class FirstResult<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var continuation: CheckedContinuation<T, any Error>?
  private var result: Result<T, any Error>?

  func wait(_ continuation: CheckedContinuation<T, any Error>) {
    lock.lock()
    if let result {
      lock.unlock()
      continuation.resume(with: result)
      return
    }
    self.continuation = continuation
    lock.unlock()
  }

  func finish(_ result: Result<T, any Error>) {
    lock.lock()
    guard self.result == nil else {
      lock.unlock()
      return
    }
    self.result = result
    let waiting = continuation
    continuation = nil
    lock.unlock()
    waiting?.resume(with: result)
  }
}

/// Fails with `TimedOut` instead of hanging when `body` does not finish in time. Never waits for the body
/// after that (a task group would), so a call that ignores cancellation fails the test instead of hanging it.
func within<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
  let first = FirstResult<T>()
  let work = Task {
    do {
      first.finish(.success(try await body()))
    } catch {
      first.finish(.failure(error))
    }
  }
  let timer = Task {
    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    first.finish(.failure(TimedOut()))
    work.cancel()
  }
  defer { timer.cancel() }
  return try await withCheckedThrowingContinuation { first.wait($0) }
}

final class URLSessionTransportTests: XCTestCase {
  func testHeadThenBodyAndHeadersInLowercase() async throws {
    let server = try TinyHTTPServer { _ in
      [
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nX-Request-Id: r-1\r\nContent-Length: 11\r\n\r\n",
        "{\"a\":", "\"b\"}  ",
      ]
    }
    defer { server.stop() }
    let transport = URLSessionTransport()
    defer { transport.invalidate() }
    let response = try await within(10) {
      try await transport.send(
        AIPayHTTPRequest(
          method: "POST", url: server.url("/v1/chat/completions"),
          headers: ["Authorization": "Bearer t", "Content-Type": "application/json"], body: Data("{}".utf8)))
    }
    XCTAssertEqual(response.status, 200)
    XCTAssertEqual(response.header("x-request-id"), "r-1")
    XCTAssertEqual(response.header("Content-Type"), "application/json")
    let body = try await within(10) { try await response.collectBody() }
    XCTAssertEqual(String(decoding: body, as: UTF8.self), "{\"a\":\"b\"}  ")
    let head = try XCTUnwrap(server.requestHeads.first)
    XCTAssertTrue(head.hasPrefix("POST /v1/chat/completions HTTP/1.1"), head)
  }

  func testErrorStatusesAreResponsesAndRedirectsAreNotFollowed() async throws {
    let server = try TinyHTTPServer { head in
      if head.hasPrefix("GET /moved") {
        return ["HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:9/elsewhere\r\nContent-Length: 0\r\n\r\n"]
      }
      return ["HTTP/1.1 503 Service Unavailable\r\nContent-Length: 2\r\nRetry-After: 3\r\n\r\n{}"]
    }
    defer { server.stop() }
    let transport = URLSessionTransport()
    defer { transport.invalidate() }
    let failed = try await within(10) {
      try await transport.send(AIPayHTTPRequest(method: "GET", url: server.url("/v1/models")))
    }
    XCTAssertEqual(failed.status, 503)
    XCTAssertEqual(failed.header("retry-after"), "3")
    let moved = try await within(10) {
      try await transport.send(
        AIPayHTTPRequest(method: "GET", url: server.url("/moved"), headers: ["Authorization": "Bearer t"]))
    }
    XCTAssertEqual(moved.status, 302)
    XCTAssertEqual(server.requestHeads.count, 2)
  }

  func testCancellingWhileWaitingForTheHeadEndsTheCall() async throws {
    let server = try TinyHTTPServer { _ in nil }  // never answers
    defer { server.stop() }
    let transport = URLSessionTransport()
    defer { transport.invalidate() }
    let error = await thrownError {
      try await within(10) { () async throws -> Int in
        let call = Task { try await transport.send(AIPayHTTPRequest(method: "GET", url: server.url("/slow"))) }
        try await Task.sleep(nanoseconds: 200_000_000)
        call.cancel()
        return try await call.value.status
      }
    }
    let failure = try XCTUnwrap(error)
    XCTAssertFalse(failure is TimedOut, "the cancelled call did not end")
    XCTAssertTrue(isCancellationError(failure), "\(failure)")
  }

  func testAnAlreadyCancelledCallSendsNothing() async throws {
    let server = try TinyHTTPServer { _ in ["HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"] }
    defer { server.stop() }
    let transport = URLSessionTransport()
    defer { transport.invalidate() }
    let error = await thrownError {
      try await within(10) { () async throws -> Int in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await transport.send(AIPayHTTPRequest(method: "GET", url: server.url("/x"))).status
      }
    }
    let failure = try XCTUnwrap(error)
    XCTAssertFalse(failure is TimedOut)
    XCTAssertTrue(isCancellationError(failure), "\(failure)")
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(server.requestHeads.count, 0)
  }

  func testNoServerIsAConnectionFailure() async throws {
    let server = try TinyHTTPServer { _ in nil }
    let url = server.url("/x")
    server.stop()  // nothing listens on the port any more
    let transport = URLSessionTransport()
    defer { transport.invalidate() }
    let error = await thrownError {
      try await within(30) { try await transport.send(AIPayHTTPRequest(method: "GET", url: url)).status }
    }
    let failure = try XCTUnwrap(error)
    XCTAssertFalse(failure is TimedOut)
    XCTAssertFalse(isCancellationError(failure), "\(failure)")
  }

  func testTheBodyStreamsWithoutALength() async throws {
    let server = try TinyHTTPServer { _ in
      ["HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\n", "data: 1\n\n"]
    }
    defer { server.stop() }
    let transport = URLSessionTransport()
    defer { transport.invalidate() }
    let response = try await within(10) {
      try await transport.send(AIPayHTTPRequest(method: "GET", url: server.url("/stream")))
    }
    let first = try await within(10) { () async throws -> Data? in
      var iterator = response.body.makeAsyncIterator()
      return try await iterator.next()
    }
    XCTAssertEqual(first.map { String(decoding: $0, as: UTF8.self) }, "data: 1\n\n")
  }
}
