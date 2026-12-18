import Foundation
import XCTest

@testable import AIPay

final class JSONValueTests: XCTestCase {
  func testParsesEveryKind() throws {
    let value = try XCTUnwrap(
      JSONValue.parse(Data(#"{"a":null,"b":true,"c":1.5,"d":"x","e":[1,2],"f":{"g":0},"h":12345678901234}"#.utf8)))
    XCTAssertEqual(value["a"], .null)
    XCTAssertTrue(value["a"]?.isNull ?? false)
    XCTAssertEqual(value["b"]?.boolValue, true)
    XCTAssertEqual(value["c"]?.doubleValue, 1.5)
    XCTAssertNil(value["c"]?.intValue, "1.5 is not an integer")
    XCTAssertEqual(value["d"]?.stringValue, "x")
    XCTAssertEqual(value["e"]?.arrayValue?.count, 2)
    XCTAssertEqual(value["f"]?["g"]?.intValue, 0)
    XCTAssertEqual(value["h"]?.intValue, 12_345_678_901_234)
    XCTAssertNil(value["missing"])
    XCTAssertNil(JSONValue.parse(Data("{".utf8)))
  }

  func testBooleansAreNotNumbers() throws {
    let value = try XCTUnwrap(JSONValue.parse(Data(#"[true,1,0,false]"#.utf8)))
    XCTAssertEqual(value, [true, 1, 0, false])
    XCTAssertNil(value.arrayValue?[0].intValue)
    XCTAssertNil(value.arrayValue?[1].boolValue)
  }

  func testIntegralNumbersEncodeWithoutAFraction() throws {
    let value: JSONValue = ["n": 7, "x": 0.2, "big": 9_007_199_254_740_992, "neg": -3]
    let text = String(decoding: try value.serialized(), as: UTF8.self)
    XCTAssertEqual(text, #"{"big":9007199254740992,"n":7,"neg":-3,"x":0.2}"#)
  }

  func testStringsAndSlashesRoundTrip() throws {
    let value: JSONValue = ["url": "https://example.com/a?b=c", "text": "台北 \"quoted\" \n 😀"]
    let data = try value.serialized()
    XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("https://example.com/a?b=c"))
    XCTAssertEqual(JSONValue.parse(data), value)
  }
}
