import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// One HTTP request as the SDK sends it.
public struct AIPayHTTPRequest: Sendable {
  public var method: String
  public var url: URL
  public var headers: [String: String]
  public var body: Data?
  /// A fixed-length multipart body. Custom transports must upload this file once, while
  /// sending the request. It is removed when the response is consumed or the call fails.
  public internal(set) var uploadFileURL: URL?

  public init(method: String, url: URL, headers: [String: String] = [:], body: Data? = nil) {
    self.method = method
    self.url = url
    self.headers = headers
    self.body = body
  }
}

extension AIPayHTTPRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  // The headers carry the access token and the Replay-Key: never print them.
  private var safeURL: String {
    url.path.contains("/v1/files") ? "<file request>" : url.absoluteString
  }
  public var description: String { "AIPayHTTPRequest(\(method) \(safeURL))" }
  public var debugDescription: String { description }
  public var customMirror: Mirror {
    Mirror(self, children: ["method": method, "url": safeURL, "headers": "<redacted>"], displayStyle: .struct)
  }
}

/// The status line and headers of a response, with the body still arriving as a byte stream.
public struct AIPayHTTPResponse: Sendable {
  public var status: Int
  /// Header names in lowercase.
  public var headers: [String: String]
  /// The body. Iterating it can throw when the connection fails after the headers arrived.
  public var body: AsyncThrowingStream<Data, any Error>

  public init(status: Int, headers: [String: String], body: AsyncThrowingStream<Data, any Error>) {
    self.status = status
    var lowercased: [String: String] = [:]
    for (name, value) in headers { lowercased[name.lowercased()] = value }
    self.headers = lowercased
    self.body = body
  }

  public func header(_ name: String) -> String? { headers[name.lowercased()] }
}

/// How the SDK talks HTTP. `URLSessionTransport` is the default; tests and apps with their own
/// networking stack can supply another.
///
/// `send` returns as soon as the status and headers arrive and throws only when no response arrived
/// at all. The SDK relies on that split: a failure before the response may be retried with the same
/// keys, a failure while reading the body is never retried automatically (the request has probably run).
public protocol AIPayHTTPTransport: Sendable {
  func send(_ request: AIPayHTTPRequest) async throws -> AIPayHTTPResponse
}

/// Body read limit for ordinary (non-streaming) responses.
let maxResponseBodyBytes = 64 * 1024 * 1024

struct ResponseBodyTooLarge: Error, CustomStringConvertible {
  let limit: Int
  var description: String { "response body exceeded \(limit) bytes" }
}

extension AIPayHTTPResponse {
  /// Reads the whole body (bounded).
  func collectBody(limit: Int = maxResponseBodyBytes) async throws -> Data {
    var data = Data()
    for try await chunk in body {
      data.append(chunk)
      if data.count > limit { throw ResponseBodyTooLarge(limit: limit) }
    }
    // A cancelled reader sees the stream end early: never hand back a partial body as complete.
    try Task.checkCancellation()
    return data
  }
}

/// The default transport, on `URLSession` with its own delegate so that the response headers and the
/// body are separate steps (the split `AIPayHTTPTransport` documents), on iOS, macOS and Linux alike.
///
/// The session does not store cookies, does not cache responses (they carry tokens and receipts) and
/// does not follow redirects (a bearer token is never forwarded to another address).
public final class URLSessionTransport: NSObject, AIPayHTTPTransport, @unchecked Sendable {
  // @unchecked: mutable state is `exchanges` and each exchange's `head`, guarded by `lock`; `session` is
  // set once in init.

  /// The shared default transport.
  public static let shared = URLSessionTransport()

  /// One request in flight. `send` keeps its own reference, so the head can arrive (or the task
  /// complete) before `send` waits for it without being lost.
  private final class Exchange {
    enum Head {
      case pending
      case waiting(CheckedContinuation<(Int, [String: String]), any Error>)
      case arrived(Result<(Int, [String: String]), any Error>)
      case delivered
    }
    var head: Head = .pending
    let body: AsyncThrowingStream<Data, any Error>.Continuation

    init(body: AsyncThrowingStream<Data, any Error>.Continuation) {
      self.body = body
    }
  }

  private let lock = NSLock()
  private var exchanges: [Int: Exchange] = [:]
  private var session: URLSession!

  /// - Parameter idleTimeout: how long a request may wait for the next bytes. The default (330 seconds)
  ///   outlasts the server's own five-minute limits, so a long non-streaming answer is not cut short.
  public init(idleTimeout: TimeInterval = 330) {
    super.init()
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    configuration.timeoutIntervalForRequest = idleTimeout
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
  }

  public func send(_ request: AIPayHTTPRequest) async throws -> AIPayHTTPResponse {
    // Already cancelled: send nothing.
    try Task.checkCancellation()
    var urlRequest = URLRequest(url: request.url)
    urlRequest.httpMethod = request.method
    for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
    let task: URLSessionDataTask
    if let file = request.uploadFileURL {
      // A streamed dataTask may add Transfer-Encoding: chunked even with a set length.
      task = session.uploadTask(with: urlRequest, fromFile: file)
    } else {
      urlRequest.httpBody = request.body
      task = session.dataTask(with: urlRequest)
    }
    let identifier = task.taskIdentifier

    var bodyContinuation: AsyncThrowingStream<Data, any Error>.Continuation!
    let body = AsyncThrowingStream<Data, any Error>(bufferingPolicy: .unbounded) { bodyContinuation = $0 }
    let exchange = Exchange(body: bodyContinuation!)
    // The consumer stopped reading (or dropped the stream): stop the transfer.
    exchange.body.onTermination = { termination in
      if case .cancelled = termination { task.cancel() }
    }
    // Registered before the task starts, so every delegate callback finds it.
    locked { exchanges[identifier] = exchange }
    task.resume()

    let (status, headers) = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<(Int, [String: String]), any Error>) in
        let ready: Result<(Int, [String: String]), any Error>? = locked {
          switch exchange.head {
          case .arrived(let result):
            exchange.head = .delivered
            return result
          case .pending:
            exchange.head = .waiting(continuation)
            return nil
          case .waiting, .delivered:
            return .failure(URLError(.unknown))  // not reachable: one send, one wait
          }
        }
        if let ready { continuation.resume(with: ready) }
      }
    } onCancel: {
      // Also when the caller was cancelled before waiting: the task then completes as cancelled and the
      // head arrives as that failure.
      task.cancel()
    }
    return AIPayHTTPResponse(status: status, headers: headers, body: body)
  }

  /// Hands the head to `send`, now or when it waits; only the first head counts.
  private func deliverHead(_ exchange: Exchange, _ result: Result<(Int, [String: String]), any Error>) {
    let waiting: CheckedContinuation<(Int, [String: String]), any Error>? = locked {
      switch exchange.head {
      case .pending:
        exchange.head = .arrived(result)
        return nil
      case .waiting(let continuation):
        exchange.head = .delivered
        return continuation
      case .arrived, .delivered:
        return nil
      }
    }
    waiting?.resume(with: result)
  }

  private func exchange(_ identifier: Int) -> Exchange? {
    locked { exchanges[identifier] }
  }

  private func remove(_ identifier: Int) -> Exchange? {
    locked { exchanges.removeValue(forKey: identifier) }
  }

  // NSLocking.withLock needs iOS 16; this package supports iOS 15.
  private func locked<T>(_ body: () throws -> T) rethrows -> T {
    lock.lock()
    defer { lock.unlock() }
    return try body()
  }

  /// Ends this transport's session once its requests finish. Only for transports you created
  /// (`URLSession` keeps its delegate until the session is invalidated); never call it on `shared`.
  public func invalidate() {
    session.finishTasksAndInvalidate()
  }
}

private func headFields(_ response: HTTPURLResponse) -> (Int, [String: String]) {
  var headers: [String: String] = [:]
  for (name, value) in response.allHeaderFields {
    if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
  }
  return (response.statusCode, headers)
}

extension URLSessionTransport: CustomReflectable {
  /// No children: `dump` never reaches the requests in flight (on Linux URLSession is a Swift class whose
  /// mirror would show their Authorization headers).
  public var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .class) }
}

extension URLSessionTransport: URLSessionDataDelegate {
  public func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    if let exchange = exchange(dataTask.taskIdentifier) {
      if let http = response as? HTTPURLResponse {
        deliverHead(exchange, .success(headFields(http)))
      } else {
        deliverHead(exchange, .failure(URLError(.badServerResponse)))
      }
    }
    completionHandler(.allow)
  }

  public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    exchange(dataTask.taskIdentifier)?.body.yield(data)
  }

  public func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // Never follow: the 3xx response itself is returned to the SDK.
    completionHandler(nil)
  }

  public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
    guard let exchange = remove(task.taskIdentifier) else { return }
    // When no head was delivered yet, the outcome is decided here: a failure means no response arrived
    // (a connection-phase failure).
    if let error {
      deliverHead(exchange, .failure(error))
    } else if let http = task.response as? HTTPURLResponse {
      deliverHead(exchange, .success(headFields(http)))
    } else {
      deliverHead(exchange, .failure(URLError(.badServerResponse)))
    }
    if let error {
      exchange.body.finish(throwing: error)
    } else {
      exchange.body.finish()
    }
  }
}
