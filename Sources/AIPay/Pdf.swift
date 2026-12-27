/// Select a PDF engine from ModelInfo.pdfInput. Only mistralOCR adds a page fee.
public enum PdfEngine: String, Sendable, Codable {
  case native
  case cloudflareAI = "cloudflare-ai"
  case pdfText = "pdf-text"
  case mistralOCR = "mistral-ocr"
}

public struct FileParserPlugin: Sendable, Equatable {
  public var engine: PdfEngine?

  public init(engine: PdfEngine? = nil) { self.engine = engine }

  /// Use this value for ResponsesParams.plugins. ChatParams.fileParser accepts the plugin itself.
  public var plugins: JSONValue {
    var parser: [String: JSONValue] = ["id": .string("file-parser")]
    if let engine { parser["pdf"] = .object(["engine": .string(engine.rawValue)]) }
    return .array([.object(parser)])
  }
}

public struct PdfInput: Sendable, Equatable {
  public let raw: JSONValue
  public var engines: [PdfEngine] {
    raw["engines"]?.arrayValue?.compactMap { $0.stringValue.flatMap(PdfEngine.init(rawValue:)) } ?? []
  }
  /// A missing default requires an explicit selection.
  public var defaultEngine: PdfEngine? { raw["default_engine"]?.stringValue.flatMap(PdfEngine.init(rawValue:)) }
  public var maximumFiles: Int? { raw["maximum_files"]?.intValue }
  public var maximumDecodedBytes: Int? { raw["maximum_decoded_bytes"]?.intValue }
  public var maximumPagesPerFile: Int? { raw["ocr"]?["maximum_pages_per_file"]?.intValue }
  public var perPageRetailUUsd: String? { raw["ocr"]?["per_page_retail_uusd"]?.stringValue }
  public var maxInputTokensReserved: Int? { raw["max_input_tokens_reserved"]?.intValue }
  public var textInputTokenCap: Int? { raw["text_input_token_cap"]?.intValue }
}

extension ModelInfo {
  public var pdfInput: PdfInput? {
    guard let data = raw["aipay"]?["pdf_input"], data.objectValue != nil else { return nil }
    return PdfInput(raw: data)
  }
}

/// Keep parsed documents private. Text and inline images are untrusted input.
/// Reuse the complete result alongside the original PDF, never the hash alone.
public struct FileAnnotation: Sendable, Equatable, CustomStringConvertible {
  public let fileHash: String
  public let name: String?
  public let content: [JSONValue]
  public let raw: JSONValue
  public var description: String { "FileAnnotation(<redacted>)" }

  public init?(json: JSONValue) {
    guard json["type"]?.stringValue == "file", let file = json["file"],
          let hash = file["hash"]?.stringValue, !hash.isEmpty,
          let parts = file["content"]?.arrayValue, !parts.isEmpty else { return nil }
    fileHash = hash
    name = file["name"]?.stringValue
    content = parts
    raw = json
  }
}
