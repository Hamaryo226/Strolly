import UIKit
import XCTest
final class PresentationTests: XCTestCase {
    func testHiddenArtworkReleasesItsImagesAndVisibleArtworkSurvivesCacheClear() {
        let app = XCUIApplication()
        app.launchArguments = ["--retain-visible-artwork"]
        app.launch()
        let covers = app.descendants(matching: .any).matching(identifier: "Loaded list artwork")
        let allLoaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in covers.count == 12 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [allLoaded], timeout: 8), .completed)
        app.buttons["Open artwork details"].tap()
        let detailArtwork = app.descendants(matching: .any)["Loaded detail artwork"]
        XCTAssertTrue(detailArtwork.waitForExistence(timeout: 5))
        app.buttons["Clear decoded cache"].tap()
        let report = app.staticTexts["Released 12 of 12 images"]
        XCTAssertTrue(report.waitForExistence(timeout: 5), app.debugDescription)
        let releasedBytes = Int(app.staticTexts["releasedArtworkBytes"].label) ?? 0
        XCTAssertGreaterThan(releasedBytes, 0)
        print("ARTWORK_RELEASED bytes=\(releasedBytes)")
        XCTAssertTrue(detailArtwork.exists)
        assertBlueArtwork(detailArtwork, in: app)
        app.navigationBars.buttons.firstMatch.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in covers.count == 12 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed)
        assertBlueArtwork(covers.firstMatch, in: app)
    }

    private func assertBlueArtwork(_ cover: XCUIElement, in app: XCUIApplication, line: UInt = #line) {
        let frame = cover.frame
        XCTAssertEqual(frame.width, 64, accuracy: 1, line: line)
        XCTAssertEqual(frame.height, 64, accuracy: 1, line: line)
        let window = app.frame
        let screenshot = XCUIScreen.main.screenshot().image
        guard let image = screenshot.cgImage else { return XCTFail("Missing screenshot", line: line) }
        let scale = CGFloat(image.width) / window.width
        let region = CGRect(x: ((frame.midX - window.minX) * scale).rounded(.down),
                            y: ((frame.midY - window.minY) * scale).rounded(.down), width: 1, height: 1)
        guard let pixel = image.cropping(to: region),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let rgba = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return XCTFail("Missing artwork pixel", line: line)
        }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertGreaterThan(Int(rgba[2]), Int(rgba[0]) + 50, line: line)
    }

    func testArtworkLoadsWhenItsFrameBecomesVisibleAtTheSamePixelSize() {
        let app = XCUIApplication()
        app.launchArguments = ["--reveal-artwork"]
        app.launch()
        let loaded = app.staticTexts["Loaded artwork"]
        XCTAssertFalse(loaded.exists)
        app.buttons["Reveal artwork"].tap()
        XCTAssertTrue(loaded.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testRepeatedPresentationRestoresControls() {
        let app = XCUIApplication()
        app.launch()
        for _ in 0..<3 {
            app.buttons["Open player"].tap()
            XCTAssertTrue(app.staticTexts["controls"].waitForExistence(timeout: 5))
            app.buttons["Close"].tap()
            XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 5))
        }
    }

    func testCancelledSystemDismissRestoresControls() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Open player"].tap()
        XCTAssertTrue(app.staticTexts["controls"].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.13)), withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(app.staticTexts["controls"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Open player"].waitForExistence(timeout: 5))
    }
}
