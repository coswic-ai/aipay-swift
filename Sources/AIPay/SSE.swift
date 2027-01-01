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

  static let chatImageBytes = 40 * 1024 * 1024
  static let maxAudioData = 12 * 1024 * 1024
  private let limit: Int

  init(allowImages: Bool = false, fixedAudio: Bool = false) {
    limit = fixedAudio ? Self.maxAudioData + 65536 : (allowImages ? Self.chatImageBytes : Self.maxEventBytes)
  }

  struct EventTooLarge: Error, CustomStringConvertible {
    let limit: Int
    var description: String { "SSE event exceeded \(limit) bytes" }
  }

  private var line: [UInt8] = []
  private var dataLines: [String] = []
  private var eventBytes = 0
  private var afterCR = false
  private var extended = false

  var atEventBoundary: Bool { line.isEmpty && dataLines.isEmpty }

  /// Only data containing a possible JSON object can carry media. Check the
  /// prefix once at the normal cap, even if the server never terminates the line.
  private func mayContainMedia() -> Bool {
    for data in dataLines {
      if let first = data.utf8.first(where: { $0 != 32 && $0 != 9 }) { return first == 0x7B }
    }
    guard line.starts(with: "data:".utf8) else { return false }
    return line.dropFirst(5).first(where: { $0 != 32 && $0 != 9 }) == 0x7B
  }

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
        if eventBytes + line.count >= limit { throw EventTooLarge(limit: limit) }
        if !extended && eventBytes + line.count >= Self.maxEventBytes {
          guard mayContainMedia() else { throw EventTooLarge(limit: Self.maxEventBytes) }
          extended = true
        }
        line.append(byte)
      }
    }
    return frames
  }

  private mutating func endLine() -> String? {
    defer { line.removeAll(keepingCapacity: line.capacity <= 256 * 1024) }
    if line.isEmpty {
      // A blank line dispatches the event (nothing when it had no data lines).
      extended = false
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
