import XCTest
import CoreGraphics
import UIKit

@MainActor
final class BottomBarGeometryTests: XCTestCase {
    func testHomeArtistCardOpensListeningStats() {
        let app = launch()
        let artist = app.buttons["home.listeningStats"]
        XCTAssertTrue(app.buttons["今日の地図"].waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
        artist.tap()
        XCTAssertTrue(app.staticTexts["リスニング分析"].waitForExistence(timeout: 8))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(artist.waitForExistence(timeout: 5))
    }

    func testOpeningRecordedSongSelectsMapAndStartsBrowsingItsDay() {
        let app = launch(arguments: ["--open-recorded-song-intent"])
        let map = app.buttons["app.tab.map"]
        XCTAssertTrue(map.waitForExistence(timeout: 10))
        // ルートにカメラが合うと、日付は折りたたまれた閲覧バーにも表示される。
        let yesterday = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                                        "昨日", "記録閲覧の絞り込み: 昨日、")).firstMatch
        XCTAssertTrue(yesterday.waitForExistence(timeout: 10))
        XCTAssertTrue(map.isSelected)
    }

    func testMapLongPressAfterVisitingHomeAndRotating() {
        let app = launch()
        defer { XCUIDevice.shared.orientation = .portrait }
        let preview = app.buttons["今日の地図"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        tapTab("map", in: app)
        XCTAssertTrue(app.buttons["すべて"].waitForExistence(timeout: 10))

        let nearby = app.navigationBars["この辺りで聴いた曲"]
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.5))
        center.press(forDuration: 0.8)
        XCTAssertTrue(nearby.waitForExistence(timeout: 8))
        nearby.buttons["閉じる"].tap()
        XCTAssertTrue(nearby.waitForNonExistence(timeout: 5))

        tapTab("home", in: app)
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["app.tab.home"].isSelected)
        tapTab("map", in: app)
        XCUIDevice.shared.orientation = .landscapeRight
        waitForRotation(in: app, checking: app.buttons["tabs.miniPlayer.expand"], isLandscape: true)
        center.press(forDuration: 0.8)
        XCTAssertTrue(nearby.waitForExistence(timeout: 8))
        nearby.buttons["閉じる"].tap()
    }

    func testMapKeepsItsModeAndGesturesAfterReturningToForeground() {
        let app = launch()
        XCTAssertTrue(app.buttons["app.tab.map"].waitForExistence(timeout: 10))
        tapTab("map", in: app)
        let allDays = app.buttons["すべて"].firstMatch
        XCTAssertTrue(allDays.waitForExistence(timeout: 8))
        if !allDays.isSelected { allDays.tap() }

        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(allDays.waitForExistence(timeout: 8))
        XCTAssertTrue(allDays.isSelected)

        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.56, dy: 0.5))
        center.press(forDuration: 0.8)
        let nearby = app.navigationBars["この辺りで聴いた曲"]
        XCTAssertTrue(nearby.waitForExistence(timeout: 8))
        nearby.buttons["閉じる"].tap()
        XCTAssertTrue(nearby.waitForNonExistence(timeout: 5))
    }

    func testHomeDockKeepsHeightAndPositionWhileScrolling() {
        let app = launch(arguments: ["--music-workspace-empty", "--reload-after", "0"])
        let top = assertAlignedDock(in: app)
        assertRenderedDock(in: app, named: "Home before scrolling")
        let heading = app.staticTexts["今日の記録"]
        let initialY = heading.frame.midY

        // 地図やカードのジェスチャーに取られないよう、ホームの右余白で縦にドラッグする。
        let scrollStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.74))
        let scrollEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.62))
        scrollStart.press(forDuration: 0.05, thenDragTo: scrollEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
        let firstScrollY = heading.frame.midY
        XCTAssertLessThan(firstScrollY, initialY - 40)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after the first scroll")

        // スクロール途中のホームを離れて戻っても、同じ位置でタブの輪郭を保持する。
        tapTab("music", in: app)
        XCTAssertTrue(app.buttons["music.search.open"].waitForExistence(timeout: 8))
        assertSameGeometry(top, assertAlignedDock(in: app))
        tapTab("home", in: app)
        XCTAssertEqual(heading.frame.midY, firstScrollY, accuracy: 2)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home at the same scroll offset after changing tabs")

        // 慣性スクロールだけでなく、表示位置を途中で細かく戻した場合も輪郭を比べる。
        let reverseEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.69))
        scrollEnd.press(forDuration: 0.05, thenDragTo: reverseEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertGreaterThan(heading.frame.midY, firstScrollY + 10)
        XCTAssertLessThan(heading.frame.midY, initialY - 10)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after reversing scroll direction")

        // ジャケットがバーの背後にある途中位置でも、地図を経由して戻る前後で輪郭を測る。
        let artworkScrollEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.53))
        scrollStart.press(forDuration: 0.05, thenDragTo: artworkScrollEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
        let artworkScrollY = heading.frame.midY
        XCTAssertLessThan(artworkScrollY, firstScrollY - 20)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home with artwork behind the dock")
        tapTab("map", in: app)
        XCTAssertTrue(app.buttons["app.tab.map"].isSelected)
        assertSameGeometry(top, assertAlignedDock(in: app))
        tapTab("home", in: app)
        XCTAssertEqual(heading.frame.midY, artworkScrollY, accuracy: 2)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home with artwork behind the dock after changing tabs")

        // 最下部へのスクロールとバウンスでも位置と高さが変わらないことを確認する。
        app.swipeUp()
        XCTAssertLessThan(heading.frame.midY, firstScrollY - 5)
        app.swipeUp()
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after scrolling")

        let player = app.buttons["tabs.miniPlayer.expand"]
        let playerFrame = player.frame
        // 長時間スリープ相当の画面再構築を、待ち時間なしで通す。
        XCUIDevice.shared.press(.home)
        app.activate()
        waitForPlayerFrame(playerFrame, player: player)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after foregrounding")

        for _ in 0..<2 {
            player.tap()
            XCTAssertFalse(app.buttons["app.tab.music"].exists)
            XCTAssertEqual(app.buttons["app.tab.home"].frame.midY, player.frame.midY, accuracy: 2)
            app.buttons["app.tab.home"].tap()
            waitForPlayerFrame(playerFrame, player: player)
            assertSameGeometry(top, assertAlignedDock(in: app))
            assertRenderedDock(in: app, named: "Home after restoring the native tab strip")
        }

        app.swipeDown()
        app.swipeDown()
        XCTAssertEqual(heading.frame.midY, initialY, accuracy: 2)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after returning to top")

        // コンテンツを上端より下へ引っ張っても、下部バーは画面の下端に留まる。
        let pullStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        let pullEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.69))
        pullStart.press(forDuration: 0.05, thenDragTo: pullEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertEqual(heading.frame.midY, initialY, accuracy: 2)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after pulling past the top edge")

        // スクロール後に設定を開閉し、同じ途中位置で薄いバーに戻らないことを確認する。
        app.buttons["home.settings"].tap()
        let settings = app.navigationBars["設定"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
        settings.buttons.firstMatch.tap()
        scrollStart.press(forDuration: 0.05, thenDragTo: scrollEnd, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertLessThan(heading.frame.midY, initialY - 40)
        assertSameGeometry(top, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after returning from Settings and scrolling")
    }

    func testDockReturnsToSamePositionAfterPlayerAndSettings() {
        let app = launch()
        let initial = assertAlignedDock(in: app)
        let player = app.buttons["tabs.miniPlayer.expand"]
        let playerFrame = player.frame
        let home = app.buttons["app.tab.home"]
        let strip = app.tabBars["app.bottomBar.tabs"]

        player.tap()
        XCTAssertFalse(strip.exists)
        XCTAssertFalse(app.buttons["app.tab.music"].exists)
        XCTAssertEqual(home.frame.width, home.frame.height, accuracy: 1)
        XCTAssertEqual(home.frame.midY, player.frame.midY, accuracy: 2)
        home.tap()
        waitForPlayerFrame(playerFrame, player: player)
        assertSameGeometry(initial, assertAlignedDock(in: app))

        app.buttons["home.settings"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5))
        XCTAssertFalse(home.exists)
        XCTAssertFalse(strip.exists)
        app.navigationBars.buttons.firstMatch.tap()
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after returning from Settings")
        tapTab("map", in: app)
        XCTAssertTrue(app.buttons["app.tab.map"].isSelected)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        tapTab("music", in: app)
        XCTAssertTrue(app.buttons["music.search.open"].waitForExistence(timeout: 8))
        assertSameGeometry(initial, assertAlignedDock(in: app))

        app.swipeUp()
        assertSameGeometry(initial, assertAlignedDock(in: app))
    }

    func testDockRestoresNativeOutlineAfterHidingAnExpandedPlayer() {
        let app = launch(arguments: ["--music-workspace-empty"])
        let initial = assertAlignedDock(in: app)
        let player = app.buttons["tabs.miniPlayer.expand"]
        let playerFrame = player.frame
        let settings = app.buttons["home.settings"]
        let settingsPage = app.navigationBars["設定"]

        player.tap()
        XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
        XCTAssertEqual(app.buttons["app.tab.home"].frame.midY, player.frame.midY, accuracy: 2)

        // 開いたプレイヤーの状態で設定へ移り、ドックとページが個別に復帰する経路を確認する。
        settings.tap()
        XCTAssertTrue(settingsPage.waitForExistence(timeout: 5))
        XCTAssertFalse(player.exists)
        XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
        XCTAssertFalse(app.buttons["app.tab.home"].exists)
        XCTAssertFalse(app.buttons["app.tab.music"].exists)
        settingsPage.buttons.firstMatch.tap()
        waitForPlayerFrame(playerFrame, player: player)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after settings hid the expanded player")

        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.57))
        let heading = app.staticTexts["今日の記録"]
        let initialY = heading.frame.midY
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertLessThan(heading.frame.midY, initialY - 40)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Scrolled Home after settings hid the expanded player")
    }

    func testScrolledDockKeepsItsOutlineWhenAppearanceChanges() {
        let device = XCUIDevice.shared
        let original = device.appearance
        defer { device.appearance = original }
        device.appearance = .dark
        let app = launch(arguments: ["--music-workspace-empty"])
        let geometry = assertAlignedDock(in: app)
        let heading = app.staticTexts["今日の記録"]
        let initialY = heading.frame.midY
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.56))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        let scrolledY = heading.frame.midY
        XCTAssertLessThan(scrolledY, initialY - 40)
        assertSameGeometry(geometry, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Scrolled Home in Dark Mode")

        let player = app.buttons["tabs.miniPlayer.expand"]
        let compactFrame = player.frame
        for appearance in [XCUIDevice.Appearance.light, .dark] {
            // タブを非表示にしたまま UIKit の表示モードを変更し、戻した直後の輪郭を確認する。
            player.tap()
            XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
            device.appearance = appearance
            app.buttons["app.tab.home"].tap()
            waitForPlayerFrame(compactFrame, player: player)
            XCTAssertEqual(heading.frame.midY, scrolledY, accuracy: 2)
            assertSameGeometry(geometry, assertAlignedDock(in: app))
            assertRenderedDock(in: app, named: "Scrolled Home after changing appearance and restoring tabs")
        }
    }

    func testNativeTabDragAndSearchKeepDockGeometry() {
        let app = launch()
        let initial = assertAlignedDock(in: app)
        let home = app.buttons["app.tab.home"]
        let music = app.buttons["app.tab.music"]
        let player = app.buttons["tabs.miniPlayer.expand"]
        let compactPlayerFrame = player.frame
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.74))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.58))
        let heading = app.staticTexts["今日の記録"]
        let topY = heading.frame.midY

        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        let scrolledY = heading.frame.midY
        XCTAssertLessThan(scrolledY, topY - 40)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Scrolled Home before switching tabs with the native lens")
        home.press(forDuration: 0.55, thenDragTo: music, withVelocity: .slow, thenHoldForDuration: 0.3)

        let search = app.buttons["music.search.open"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(music.isSelected)
        assertSameGeometry(initial, assertAlignedDock(in: app))

        for _ in 0..<2 {
            search.tap()
            let field = app.textFields["music.search.field"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
            app.buttons["music.search.close"].tap()
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            // 検索を連続で開閉しても、バーが復帰した時点で元の位置と高さを保つ。
            assertSameGeometry(initial, assertAlignedDock(in: app))
        }
        tapTab("home", in: app)
        XCTAssertTrue(app.buttons["home.settings"].waitForExistence(timeout: 5))
        XCTAssertEqual(heading.frame.midY, scrolledY, accuracy: 2)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after dismissing the search keyboard")

        // スクロール途中でプレイヤーを展開し、指で戻したあともネイティブのタブを使える。
        player.tap()
        XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
        home.tap()
        waitForPlayerFrame(compactPlayerFrame, player: player)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Scrolled Home after restoring the native tab bar")
        home.press(forDuration: 0.55, thenDragTo: music, withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        XCTAssertTrue(music.isSelected)
        assertSameGeometry(initial, assertAlignedDock(in: app))
    }

    func testDockAfterFullScreenPlayerAndNavigationWithWidePlayer() {
        let app = launch()
        let initial = assertAlignedDock(in: app)
        let player = app.buttons["tabs.miniPlayer.expand"]
        let home = app.buttons["app.tab.home"]

        player.tap()
        XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
        player.tap()
        let grabber = app.descendants(matching: .any)["player.expanded.handle"].firstMatch
        XCTAssertTrue(grabber.waitForExistence(timeout: 8))
        let output = app.staticTexts["player.audioOutput.deviceName"]
        XCTAssertTrue(output.waitForExistence(timeout: 5))
        let deviceName = output.label
        XCTAssertFalse(deviceName.isEmpty)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(grabber.waitForExistence(timeout: 5))
        XCTAssertTrue(output.waitForExistence(timeout: 5))
        XCTAssertEqual(output.label, deviceName)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.84))
        start.press(forDuration: 0.08, thenDragTo: end)
        XCTAssertTrue(grabber.waitForNonExistence(timeout: 8))
        XCTAssertTrue(home.waitForExistence(timeout: 8))

        // 幅を広げたプレイヤーを表示したまま、後ろのページのリンクをタップする。
        XCTAssertFalse(app.tabBars["app.bottomBar.tabs"].exists)
        app.buttons["今日の地図"].tap()
        XCTAssertTrue(app.buttons["app.tab.map"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["app.tab.map"].isSelected)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        tapTab("home", in: app)
        assertSameGeometry(initial, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Home after using the full-screen player and opening the map")
    }

    func testNativeTabHeightIsStableWithLargeTextAndRotation() {
        let standardApp = launch(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"])
        let standardTextGeometry = assertAlignedDock(in: standardApp)
        standardApp.terminate()

        let app = launch(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"])
        defer { XCUIDevice.shared.orientation = .portrait }
        let portrait = assertAlignedDock(in: app)
        // 文字サイズで広がるのは展開したプレイヤー。通常のタブとジャケットの位置は共通。
        assertSameGeometry(standardTextGeometry, portrait)
        assertRenderedDock(in: app, named: "Large text in portrait")

        let player = app.buttons["tabs.miniPlayer.expand"]
        let compactFrame = player.frame
        player.tap()
        let home = app.buttons["app.tab.home"]
        XCTAssertGreaterThan(player.frame.height, compactFrame.height)
        XCTAssertEqual(home.frame.width, home.frame.height, accuracy: 1)
        XCTAssertEqual(home.frame.midY, compactFrame.midY, accuracy: 2)
        XCTAssertEqual(home.frame.midY, player.frame.midY, accuracy: 2)

        // バーを隠した状態で回転しても、表示に戻したときは現在の寸法で揃える。
        XCUIDevice.shared.orientation = .landscapeRight
        waitForRotation(in: app, checking: home, isLandscape: true)
        XCTAssertFalse(app.buttons["app.tab.music"].exists)
        XCTAssertEqual(home.frame.midY, player.frame.midY, accuracy: 2)
        home.tap()
        waitForRotation(in: app, checking: player, isLandscape: true)
        let landscape = assertAlignedDock(in: app)
        XCTAssertEqual(landscape[0].height, portrait[0].height, accuracy: 2)
        assertRenderedDock(in: app, named: "Large text in landscape")

        XCUIDevice.shared.orientation = .portrait
        waitForRotation(in: app, checking: player, isLandscape: false)
        assertSameGeometry(portrait, assertAlignedDock(in: app))
        assertRenderedDock(in: app, named: "Large text after returning to portrait")
    }

    private func launch(arguments: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-onboardingCompleted", "YES", "-autoRecordingEnabled", "NO",
                               "--music-workspace-demo", "--music-workspace-start-on-home"] + arguments
        app.launch()
        // Simulator がインストール直後に起動引数なしで開いた場合は、デモの引数で開き直す。
        if app.staticTexts["Music leaves\na trail."].exists {
            app.terminate()
            app.launch()
        }
        return app
    }

    @discardableResult
    private func captureDock(named name: String) -> XCUIScreenshot {
        // アクセシビリティの枠に含まれないガラスの輪郭も目視で確認できるようにする。
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        return screenshot
    }

    private func assertRenderedDock(in app: XCUIApplication, named name: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let window = app.frame
        let player = app.buttons["tabs.miniPlayer.expand"].frame.offsetBy(dx: -window.minX, dy: -window.minY)
        let map = app.buttons["app.tab.map"].frame
        let music = app.buttons["app.tab.music"].frame
        // ラベル・アイコンを避けた位置で、ガラスの上下の輪郭を画素から測る。
        let tabsX = (map.midX + music.midX) / 2 - window.minX
        let screenshot = captureDock(named: name).image
        // 横向きでは UIImage の向きだけが変わり、CGImage の画素は縦向きのまま届く。
        let uprightImage = if screenshot.imageOrientation == .up {
            screenshot
        } else {
            UIGraphicsImageRenderer(size: screenshot.size, format: screenshot.imageRendererFormat).image { _ in
                screenshot.draw(at: .zero)
            }
        }
        guard let image = uprightImage.cgImage,
              let tabs = glassEdges(in: image, at: tabsX, around: player, windowWidth: window.width),
              let playerGlass = glassEdges(in: image, at: player.midX, around: player, windowWidth: window.width,
                                           tolerance: 2.5) else {
            XCTFail("Could not locate both dock outlines in \(name). Screen: \(window), tabs x: \(tabsX), player: \(player)",
                    file: file, line: line)
            return
        }
        // 両方のガラスをボタン枠と比較し、描画された左右の中心も直接比較する。
        XCTAssertEqual(playerGlass.lowerBound, player.minY, accuracy: 2.5, "\(name) player top edge", file: file, line: line)
        XCTAssertEqual(playerGlass.upperBound, player.maxY, accuracy: 2.5, "\(name) player bottom edge", file: file, line: line)
        XCTAssertEqual(tabs.lowerBound, player.minY, accuracy: 2.5, "\(name) top edge", file: file, line: line)
        XCTAssertEqual(tabs.upperBound, player.maxY, accuracy: 2.5, "\(name) bottom edge", file: file, line: line)
        XCTAssertEqual(tabs.upperBound - tabs.lowerBound, player.height, accuracy: 4,
                       "\(name) tab height", file: file, line: line)
        XCTAssertEqual((tabs.lowerBound + tabs.upperBound) / 2, (playerGlass.lowerBound + playerGlass.upperBound) / 2,
                       accuracy: 2.5, "\(name) vertical alignment", file: file, line: line)
    }

    private func glassEdges(in image: CGImage, at x: CGFloat, around frame: CGRect,
                            windowWidth: CGFloat, tolerance: CGFloat = 4) -> ClosedRange<CGFloat>? {
        // プレイヤー側は円の上下端に絞り、すぐ外に見える背後のカードの縁を避ける。
        let scale = CGFloat(image.width) / windowWidth
        let firstRow = Int(((frame.minY - tolerance) * scale).rounded(.down))
        let lastRow = Int(((frame.maxY + tolerance) * scale).rounded(.up))
        let width = max(1, Int(12 * scale))
        let height = lastRow - firstRow
        let region = CGRect(x: Int(x * scale) - width / 2, y: firstRow, width: width, height: height)
        guard let strip = image.cropping(to: region),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(strip, in: CGRect(origin: .zero, size: region.size))
        let brightness = (0..<height).map { row in
            let sum = (0..<width).reduce(0) { total, column in
                let offset = (row * width + column) * 4
                return total + Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])
            }
            return sum / (3 * width)
        }
        let changes = zip(brightness, brightness.dropFirst()).map { abs($0 - $1) }
        func edge(near y: CGFloat) -> CGFloat? {
            let center = Int(y * scale) - firstRow
            let radius = Int(tolerance * scale)
            let candidates = max(0, center - radius)...min(changes.count - 1, center + radius)
            guard let row = candidates.max(by: { changes[$0] < changes[$1] }), changes[row] >= 6 else { return nil }
            return CGFloat(firstRow + row + 1) / scale
        }
        guard let top = edge(near: frame.minY), let bottom = edge(near: frame.maxY) else { return nil }
        return top...bottom
    }

    private func assertAlignedDock(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> [CGRect] {
        let player = app.buttons["tabs.miniPlayer.expand"]
        XCTAssertTrue(player.exists || player.waitForExistence(timeout: 10), file: file, line: line)
        let playerFrame = player.frame
        XCTAssertEqual(playerFrame.height, 60, accuracy: 1, file: file, line: line)
        XCTAssertEqual(playerFrame.height, playerFrame.width, accuracy: 1, file: file, line: line)
        let strip = app.tabBars["app.bottomBar.tabs"]
        XCTAssertTrue(strip.exists, file: file, line: line)
        let stripFrame = strip.frame
        // UIKit の枠が縮むとガラスも薄くなり、枠が伸びるとガラスが下にずれる。
        // アクセシビリティの枠とスクリーンショットの輪郭を両方確認する。
        XCTAssertEqual(stripFrame.height, playerFrame.height + 21, accuracy: 0.5, file: file, line: line)
        XCTAssertEqual(stripFrame.minY, playerFrame.minY, accuracy: 2, file: file, line: line)
        // UIKit の横の描画余白を除いた表示幅とプレイヤーの間隔を検証する。
        let stripWidth = stripFrame.width - 40
        let dockWidth = stripWidth + 8 + playerFrame.width
        XCTAssertEqual(stripFrame.maxX - 20 + 8, playerFrame.minX, accuracy: 1, file: file, line: line)
        XCTAssertEqual((stripFrame.minX + 20 + playerFrame.maxX) / 2, app.frame.midX, accuracy: 1,
                       file: file, line: line)
        if app.frame.width < app.frame.height {
            XCTAssertEqual(dockWidth, min(520, app.frame.width - 40), accuracy: 1, file: file, line: line)
        }
        let bottomGap = app.frame.maxY - playerFrame.maxY
        XCTAssertTrue((3...36).contains(bottomGap), "Dock bottom gap: \(bottomGap)", file: file, line: line)
        let tabs = ["home", "map", "music"].map { name in
            let tab = app.buttons["app.tab.\(name)"]
            XCTAssertTrue(tab.exists || tab.waitForExistence(timeout: 5), file: file, line: line)
            let frame = tab.frame
            XCTAssertGreaterThanOrEqual(frame.height, 50, file: file, line: line)
            XCTAssertEqual(frame.midY, playerFrame.midY, accuracy: 2, file: file, line: line)
            return frame
        }
        return tabs + [playerFrame, stripFrame]
    }

    private func tapTab(_ name: String, in app: XCUIApplication) {
        let frame = app.buttons["app.tab.\(name)"].frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY))
            .tap()
    }

    private func waitForRotation(in app: XCUIApplication, checking control: XCUIElement, isLandscape: Bool) {
        let rotationFinished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let window = app.frame
            let frame = control.frame
            return (window.width > window.height) == isLandscape && abs(frame.width - frame.height) < 1
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rotationFinished], timeout: 5), .completed)
    }

    private func waitForPlayerFrame(_ expected: CGRect, player: XCUIElement,
                                    file: StaticString = #filePath, line: UInt = #line) {
        // 復帰や横幅のバウンドが終わってから、静止時の寸法を比較する。
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let frame = player.frame
            return abs(frame.midY - expected.midY) < 0.5 && abs(frame.midX - expected.midX) < 0.5
                && abs(frame.height - expected.height) < 0.5 && abs(frame.width - expected.width) < 0.5
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed, file: file, line: line)
    }

    private func assertSameGeometry(_ expected: [CGRect], _ actual: [CGRect],
                                    file: StaticString = #filePath, line: UInt = #line) {
        for (expectedFrame, actualFrame) in zip(expected, actual) {
            XCTAssertEqual(actualFrame.midX, expectedFrame.midX, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actualFrame.midY, expectedFrame.midY, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actualFrame.width, expectedFrame.width, accuracy: 1, file: file, line: line)
            XCTAssertEqual(actualFrame.height, expectedFrame.height, accuracy: 1, file: file, line: line)
        }
    }
}
