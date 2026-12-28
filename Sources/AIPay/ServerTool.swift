/// Early exits for hosted tools. Use positive thresholds. More calls and a
/// final answer may still be billed after a threshold is reached.
public enum ServerToolStop: Sendable, Equatable {
  /// A limit of s permits up to s + 1 tool rounds before the final answer.
  case stepCountIs(Int)
  /// Measured at upstream prices. The full reservation still applies.
  case maxCost(Double)
  case maxTokensUsed(Int)
  case finishReasonIs(String)

  public var value: JSONValue {
    switch self {
    case let .stepCountIs(s):
      return ["type": "step_count_is", "step_count": .number(Double(s))]
    case let .maxCost(dollars):
      return ["type": "max_cost", "max_cost_in_dollars": .number(dollars)]
    case let .maxTokensUsed(tokens):
      return ["type": "max_tokens_used", "max_tokens": .number(Double(tokens))]
    case let .finishReasonIs(reason):
      return ["type": "finish_reason_is", "reason": .string(reason)]
    }
  }

  /// Encode the same list for ResponsesParams.stopServerToolsWhen.
  public static func list(_ conditions: [ServerToolStop]) -> JSONValue {
    .array(conditions.map(\.value))
  }
}

/// A server-side call. Include it in ChatParams.serverTools or pass its
/// value in the tools array of MessagesParams and ResponsesParams.
public struct ServerTool: Sendable, Equatable {
  public let value: JSONValue

  public enum WebFetchVersion: String, CaseIterable, Sendable {
    case standard = "web_fetch"
    case v20250910 = "web_fetch_20250910"
    case v20260209 = "web_fetch_20260209"
    case v20260309 = "web_fetch_20260309"
    case v20260318 = "web_fetch_20260318"
  }

  /// The timezone is an IANA identifier such as Asia/Taipei.
  public static func datetime(timezone: String? = nil) -> ServerTool {
    var fields: [String: JSONValue] = ["type": .string("datetime")]
    fields["timezone"] = timezone.map(JSONValue.string)
    return ServerTool(value: .object(fields))
  }

  /// Limit sites with allowedDomains when processing private data.
  /// Use only one list. Web content may contain misleading instructions.
  public static func webFetch(
    maxUses: Int? = nil, maxContentTokens: Int? = nil,
    allowedDomains: [String]? = nil, blockedDomains: [String]? = nil,
    version: WebFetchVersion = .standard
  ) -> ServerTool {
    var fields: [String: JSONValue] = ["type": .string(version.rawValue)]
    if version != .standard { fields["name"] = .string("web_fetch") }
    fields["max_uses"] = maxUses.map { .number(Double($0)) }
    fields["max_content_tokens"] = maxContentTokens.map { .number(Double($0)) }
    fields["allowed_domains"] = allowedDomains.map { .array($0.map(JSONValue.string)) }
    fields["blocked_domains"] = blockedDomains.map { .array($0.map(JSONValue.string)) }
    return ServerTool(value: .object(fields))
  }
}
