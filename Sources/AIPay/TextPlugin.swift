/// A long conversation can lose middle messages and their attachments.
/// Response healing is best-effort, for completed non-streaming JSON answers.
public enum TextPlugin: Sendable, Equatable {
  case contextCompression(enabled: Bool = true)
  case responseHealing(enabled: Bool = true)

  public var value: JSONValue {
    switch self {
    case .contextCompression(let enabled):
      return .object(["id": .string("context-compression"), "enabled": .bool(enabled), "engine": .string("middle-out")])
    case .responseHealing(let enabled):
      return .object(["id": .string("response-healing"), "enabled": .bool(enabled)])
    }
  }
}

/// Omit transforms when passing contextCompression. An empty array disables compression.
public enum TextTransform: String, Encodable, Sendable {
  case middleOut = "middle-out"
}

func mergedTextPlugins(_ raw: JSONValue?, _ plugins: [TextPlugin]?) throws -> JSONValue? {
  guard let plugins else { return raw }
  if let raw, raw.arrayValue == nil {
    throw EncodingError.invalidValue(raw, .init(codingPath: [], debugDescription: "Expected an array of plugins"))
  }
  return .array((raw?.arrayValue ?? []) + plugins.map { $0.value })
}
