import Foundation
import XCTest

final class SpotlightIndexStateTests: XCTestCase {
    func testTokenDependsOnContentAndMembershipRegardlessOfReadOrder() throws {
        let first = UUID()
        let second = UUID()
        let track = song(place: nil)
        let located = song(place: "藤沢")
        var one = SpotlightIndexState()
        XCTAssertTrue(try one.update(track, id: first))
        XCTAssertTrue(try one.update(located, id: second))
        var two = SpotlightIndexState()
        XCTAssertTrue(try two.update(located, id: second))
        XCTAssertTrue(try two.update(track, id: first))
        XCTAssertEqual(one.token(period: 1), two.token(period: 1))
        XCTAssertFalse(try two.update(track, id: first))

        XCTAssertTrue(try two.update(located, id: first))
        XCTAssertNotEqual(one.token(period: 1), two.token(period: 1))
        one.retain([second: track.heardAt])
        two.retain([second: track.heardAt])
        XCTAssertEqual(one.token(period: 1), two.token(period: 1))
    }

    func testLocaleAndTimeZoneChangesInvalidateDisplayContent() throws {
        let id = UUID()
        let value = song(place: nil)
        let japanese = Locale(identifier: "ja_JP")
        let english = Locale(identifier: "en_US")
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let japan = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        var state = SpotlightIndexState()
        XCTAssertTrue(try state.update(value, id: id, locale: japanese, timeZone: japan))
        let original = state.token(period: 1)
        XCTAssertTrue(try state.update(value, id: id, locale: english, timeZone: japan))
        XCTAssertNotEqual(state.token(period: 1), original)
        XCTAssertTrue(try state.update(value, id: id, locale: japanese, timeZone: utc))
        XCTAssertNotEqual(state.token(period: 1), original)
    }

    func testTokenRequiresRefreshInTheNextPeriodAndFitsClientState() {
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let period = SpotlightIndexState.refreshPeriod(at: origin)
        XCTAssertEqual(period, SpotlightIndexState.refreshPeriod(at: origin + 6 * 86_400))
        let next = SpotlightIndexState.refreshPeriod(at: origin + 7 * 86_400)
        let snapshot = SpotlightIndexState()
        XCTAssertNotEqual(snapshot.token(period: period), snapshot.token(period: next))
        XCTAssertLessThan(snapshot.token(period: period).count, 250)
    }

    private func song(place: String?) -> SpotlightIndexState.Song {
        SpotlightIndexState.Song(title: "記録した曲", artist: "Artist",
                                 heardAt: Date(timeIntervalSinceReferenceDate: 800_000_000), place: place, artworkURL: nil)
    }
}
