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
}
