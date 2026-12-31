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

/// Combined counts for every model round. Other native usage represents the final round.
public struct DeferredToolsDetails: Sendable, Equatable {
  public let turns: Int
  public let promptTokens: Int
  public let completionTokens: Int
  public let totalTokens: Int

  init?(_ raw: JSONValue?) {
    guard let raw, let turns = raw["turns"]?.intValue, turns > 0,
      let prompt = raw["prompt_tokens"]?.intValue, prompt >= 0,
      let completion = raw["completion_tokens"]?.intValue, completion >= 0,
      let total = raw["total_tokens"]?.intValue, total >= prompt, total - prompt == completion
    else { return nil }
    self.turns = turns
    promptTokens = prompt
    completionTokens = completion
    totalTokens = total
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

  /// Request a file edit proposal on Responses. Omit the engine for the default,
  /// or use a value from responsesApplyPatchEngines. No files are opened or changed.
  public static func applyPatch(engine: String? = nil) -> JSONValue {
    var fields: [String: JSONValue] = ["type": .string("apply_patch")]
    if let engine { fields["parameters"] = .object(["engine": .string(engine)]) }
    return .object(fields)
  }

  /// Add directly to MessagesParams.tools or ResponsesParams.tools on a model
  /// listing tool_search. Include a deferred function. maxResults ranges from 1 to 50.
  public static func toolSearch(maxResults: Int? = nil) -> JSONValue {
    var fields: [String: JSONValue] = ["type": .string("tool_search")]
    if let maxResults {
      fields["parameters"] = .object(["max_results": .number(Double(maxResults))])
    }
    return .object(fields)
  }

  /// For Responses. Answer each tool_search_call with a tool_search_output
  /// containing only matching function definitions declared on this request.
  public static func clientToolSearch(
    description: String? = nil, parameters: [String: JSONValue]? = nil
  ) -> JSONValue {
    var fields: [String: JSONValue] = ["type": .string("tool_search"), "execution": .string("client")]
    fields["description"] = description.map(JSONValue.string)
    fields["parameters"] = parameters.map(JSONValue.object)
    return .object(fields)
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
