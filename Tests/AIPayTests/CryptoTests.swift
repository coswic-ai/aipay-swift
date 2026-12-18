import Foundation
import XCTest

@testable import AIPay

final class CryptoTests: XCTestCase {
  private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

  func testSHA256KnownAnswers() {
    // FIPS 180-4 examples and the block-boundary lengths around 55/56/64 bytes.
    XCTAssertEqual(hex(SHA256.hash([])), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(hex(SHA256.hash(Array("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    XCTAssertEqual(
      hex(SHA256.hash(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8))),
      "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    XCTAssertEqual(
      hex(
        SHA256.hash(
          Array(
            "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"
              .utf8))),
      "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1")
    XCTAssertEqual(
      hex(SHA256.hash([UInt8](repeating: 0x61, count: 1_000_000))),
      "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    XCTAssertEqual(
      hex(SHA256.hash([UInt8](repeating: 0x61, count: 55))),
      "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318")
    XCTAssertEqual(
      hex(SHA256.hash([UInt8](repeating: 0x61, count: 56))),
      "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a")
    XCTAssertEqual(
      hex(SHA256.hash([UInt8](repeating: 0x61, count: 64))),
      "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb")
  }

  func testPKCEChallengeMatchesRFC7636AppendixB() {
    XCTAssertEqual(
      AIPayCrypto.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
      "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
  }

  func testBase64URLAndRandomValues() {
    XCTAssertEqual(AIPayCrypto.base64URL([0xFB, 0xFF, 0xBF]), "-_-_")
    XCTAssertEqual(AIPayCrypto.base64URL([0x61]), "YQ")
    let verifier = AIPayCrypto.randomBase64URL(32)
    XCTAssertEqual(verifier.count, 43)
    XCTAssertTrue(verifier.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    XCTAssertNotEqual(AIPayCrypto.randomBase64URL(32), verifier)

    let uuid = AIPayCrypto.randomUUID()
    XCTAssertNotNil(UUID(uuidString: uuid))
    XCTAssertEqual(uuid, uuid.lowercased())
    let characters = Array(uuid)
    XCTAssertEqual(characters[14], "4", "version 4")
    XCTAssertTrue("89ab".contains(characters[19]), "RFC 4122 variant")

    let replayKey = generateReplayKey()
    XCTAssertEqual(replayKey.count, 43)
    XCTAssertGreaterThanOrEqual(Set(replayKey).count, 12)
  }
}
