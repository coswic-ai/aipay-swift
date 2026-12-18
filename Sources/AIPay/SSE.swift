import Foundation

/// Splits a server-sent-events byte stream into `data` payloads (the chat `stream: true` wire format):
/// each event is `data: <json>` lines ended by a blank line; `data: [DONE]` comes out as `[DONE]`.
///
/// Follows the SSE specification: `\n`, `\r\n` and `\r` all end a line (also when split across chunks),
/// comment lines (`: keep-alive`) and other fields are ignored, several `data` lines join with `\n`, and
/// an event left without its blank line at the end of the stream is dropped.
struct SSEDataFrameParser {
  /// One event may not grow past this (the server's content limit plus overhead): a stream that never
  /// sends the blank line must not buffer without bound.
  static let maxEventBytes = 8 * 1024 * 1024

  struct EventTooLarge: Error, CustomStringConvertible {
    var description: String { "SSE event exceeded \(SSEDataFrameParser.maxEventBytes) bytes" }
  }

  private var line: [UInt8] = []
  private var dataLines: [String] = []
  private var eventBytes = 0
  private var afterCR = false

  /// Feeds the next chunk of bytes; returns the payloads of the events it completed, in order.
  mutating func feed(_ chunk: Data) throws -> [String] {
    var frames: [String] = []
    for byte in chunk {
      if afterCR {
        afterCR = false
        if byte == 0x0A { continue }  // the LF of a CRLF pair
      }
      if byte == 0x0A || byte == 0x0D {
        afterCR = byte == 0x0D
        if let frame = endLine() { frames.append(frame) }
      } else {
        line.append(byte)
        if eventBytes + line.count > Self.maxEventBytes { throw EventTooLarge() }
      }
    }
    return frames
  }

  private mutating func endLine() -> String? {
    defer { line.removeAll(keepingCapacity: true) }
    if line.isEmpty {
      // A blank line dispatches the event (nothing when it had no data lines).
      guard !dataLines.isEmpty else { return nil }
      let frame = dataLines.joined(separator: "\n")
      dataLines.removeAll()
      eventBytes = 0
      return frame
    }
    if line[0] == 0x3A { return nil }  // ":" starts a comment
    let colon = line.firstIndex(of: 0x3A)
    let name = colon.map { line[..<$0] } ?? line[...]
    guard name.elementsEqual("data".utf8) else { return nil }
    var start = colon.map { $0 + 1 } ?? line.endIndex
    if start < line.endIndex, line[start] == 0x20 { start += 1 }  // one optional space after the colon
    dataLines.append(String(decoding: line[start...], as: UTF8.self))
    eventBytes += line.count + 1
    return nil
  }
}
