import XCTest
final class SettingsTests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testSettingsSaveAndDeleteCredentials() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Apple Music"].tap()
        app.buttons["歌詞・動画と認証"].tap()
        let field = app.secureTextFields["appleMusic.userToken"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["appleMusic.saveCredentials"].isEnabled)
        field.tap()
        field.typeText("local-ui-test-token")
        app.buttons["appleMusic.saveCredentials"].tap()
        XCTAssertTrue(app.staticTexts["この端末に保存しました"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["appleMusic.saveCredentials"].isEnabled)
        XCTAssertTrue(app.staticTexts["appleMusic.authenticationStatus"].label.contains("ユーザートークン"))
        // Reopen: saved secrets must not be copied back into the input field.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["歌詞・動画と認証"].tap()
        XCTAssertFalse(app.buttons["appleMusic.saveCredentials"].isEnabled)
        app.buttons["appleMusic.deleteCredentials"].tap()
        XCTAssertTrue(app.staticTexts["保存した認証情報を削除しました"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["appleMusic.authenticationStatus"].label.contains("MusicKit"))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
