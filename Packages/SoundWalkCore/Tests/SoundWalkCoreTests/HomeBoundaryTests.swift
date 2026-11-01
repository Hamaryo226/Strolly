import XCTest
@testable import SoundWalkCore

final class HomeBoundaryTests: XCTestCase {
    func testArriveAndDepartWithAccuracyMargin() {
        XCTAssertEqual(HomeBoundary.isHome(distance: 100, accuracy: 20, age: 0, previous: false), true)
        XCTAssertEqual(HomeBoundary.isHome(distance: 290, accuracy: 20, age: 0, previous: true), false)
    }
    func testBoundaryDoesNotOscillate() {
        for distance in [140.0, 160, 200, 240, 260] {
            XCTAssertEqual(HomeBoundary.isHome(distance: distance, accuracy: 30, age: 0, previous: true), true)
            XCTAssertEqual(HomeBoundary.isHome(distance: distance, accuracy: 30, age: 0, previous: false), false)
        }
    }
    func testUncertainFixCannotResumeRecording() {
        XCTAssertNil(HomeBoundary.isHome(distance: 500, accuracy: 500, age: 0, previous: nil))
        XCTAssertNil(HomeBoundary.isHome(distance: 500, accuracy: 5, age: 60, previous: nil))
        XCTAssertEqual(HomeBoundary.isHome(distance: 500, accuracy: -1, age: 0, previous: true), true)
        XCTAssertEqual(HomeBoundary.isHome(distance: 500, accuracy: 5, age: -60, previous: true), true)
    }
}
