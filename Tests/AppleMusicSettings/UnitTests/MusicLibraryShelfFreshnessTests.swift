import Foundation
import XCTest

final class MusicLibraryShelfFreshnessTests: XCTestCase {
    func testPartialSuccessRetriesOnlyMissingShelves() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var freshness = MusicLibraryShelfFreshness()
        XCTAssertEqual(freshness.pending(revision: 1, now: now, freshFor: 600), MusicLibraryShelf.allCases)

        freshness.didLoad([.recent, .playlists, .songs], revision: 1, at: now)
        XCTAssertEqual(freshness.pending(revision: 1, now: now, freshFor: 600), [.artists])

        let retryAt = now.addingTimeInterval(60)
        freshness.didLoad([.artists], revision: 1, at: retryAt)
        XCTAssertTrue(freshness.pending(revision: 1, now: retryAt, freshFor: 600).isEmpty)
        XCTAssertEqual(freshness.pending(revision: 1, now: now.addingTimeInterval(600), freshFor: 600),
                       [.recent, .playlists, .songs])
    }

    func testLibraryRevisionInvalidatesPreviouslySuccessfulShelves() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var freshness = MusicLibraryShelfFreshness()
        freshness.didLoad(MusicLibraryShelf.allCases, revision: 1, at: now)
        XCTAssertEqual(freshness.pending(revision: 2, now: now, freshFor: 600), MusicLibraryShelf.allCases)
        freshness.didLoad([.playlists], revision: 2, at: now)
        XCTAssertEqual(freshness.pending(revision: 2, now: now, freshFor: 600), [.recent, .artists, .songs])
    }

    func testReusingPlaylistsDoesNotExtendTheirOriginalExpiration() {
        let fetched = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let opened = fetched.addingTimeInterval(590)
        let stamp = MusicLibraryShelfFreshness.LoadStamp(revision: 4, date: fetched)
        XCTAssertTrue(stamp.isFresh(revision: 4, now: opened, freshFor: 600))
        XCTAssertFalse(stamp.isFresh(revision: 5, now: opened, freshFor: 600))
        XCTAssertFalse(stamp.isFresh(revision: 4, now: fetched.addingTimeInterval(-1), freshFor: 600))

        var freshness = MusicLibraryShelfFreshness()
        freshness.didLoad([.recent, .artists, .songs], revision: 4, at: opened)
        freshness.didLoad([.playlists], revision: 4, at: stamp.date)
        let expired = fetched.addingTimeInterval(600)
        XCTAssertFalse(stamp.isFresh(revision: 4, now: expired, freshFor: 600))
        XCTAssertEqual(freshness.pending(revision: 4, now: expired, freshFor: 600), [.playlists])
    }
}
