import XCTest
@testable import SoundWalkCore

final class MusicTextMatchingTests: XCTestCase {
    func testNamesMatchIgnoringWidthCaseAndSpaces() {
        XCTAssertTrue(MusicTextMatching.matches("ＹＯＡＳＯＢＩ", "yoasobi"))
        XCTAssertTrue(MusicTextMatching.matches("Mrs. GREEN APPLE", "Mrs GREEN APPLE"))
        XCTAssertTrue(MusicTextMatching.matches("春野", "春野"))
        XCTAssertFalse(MusicTextMatching.matches("春野", "秋山"))
        XCTAssertFalse(MusicTextMatching.matches("", "a"))
    }

    func testASCIINormalizationKeepsOnlyLowercaseLettersAndDigits() {
        let ascii = String(decoding: (0...127).map(UInt8.init), as: UTF8.self)
        XCTAssertEqual(MusicTextMatching.normalized(ascii),
                       "0123456789abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz")
        XCTAssertEqual(MusicTextMatching.normalized("Mrs. GREEN APPLE (Live) #01"), "mrsgreenapplelive01")
    }

    func testNormalizationPreservesExistingUnicodeWidthAndCaseRules() {
        let names = ["ガラスの音 ｶﾞﾗｽ Ｖｏｌ．２", "Beyoncé – déja\u{0300} vu", "İstanbul İSTANBUL",
                     "音楽 🎵 𠮷野", "ΑΥΓΉ", String(repeating: "Ａ－中・ｶﾞİ𠮷 ", count: 64)]
        for name in names {
            let folded = name.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? name
            let expected = String(folded.lowercased().unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0)
            }.map(Character.init))
            XCTAssertEqual(Array(MusicTextMatching.normalized(name).utf8), Array(expected.utf8), name)
        }
        XCTAssertTrue(MusicTextMatching.matches("ガラスの音", "ｶﾞﾗｽの音"))
    }
}
