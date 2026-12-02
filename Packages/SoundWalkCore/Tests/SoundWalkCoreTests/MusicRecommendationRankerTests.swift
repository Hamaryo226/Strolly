import XCTest
@testable import SoundWalkCore

final class MusicRecommendationRankerTests: XCTestCase {
    typealias C = MusicRecommendationRanker.Candidate
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func testNewReleasesRejectOldUnknownAndFutureDates() {
        let songs = [C(id: "new", title: "New", artist: "A", releaseDate: now),
                     C(id: "edge", title: "Edge", artist: "B", releaseDate: now.addingTimeInterval(-90 * 86400)),
                     C(id: "old", title: "Old", artist: "C", releaseDate: now.addingTimeInterval(-91 * 86400)),
                     C(id: "future", title: "Future", artist: "D", releaseDate: now.addingTimeInterval(1)),
                     C(id: "unknown", title: "Unknown", artist: "E")]
        XCTAssertEqual(Set(MusicRecommendationRanker.select(songs, mode: .newReleases, now: now, seed: 1).map(\.id)), ["new", "edge"])
    }
    func testFiltersDislikedUnplayableRecentAndKnownDiscovery() {
        let songs = [C(id: "ok", title: "Ok", artist: "A"), C(id: "bad", title: "Bad", artist: "B", disliked: true),
                     C(id: "no", title: "No", artist: "C", playable: false), C(id: "recent", title: "Recent", artist: "D", recentlyPlayed: true),
                     C(id: "known", title: "Known", artist: "E", known: true)]
        XCTAssertEqual(MusicRecommendationRanker.select(songs, mode: .discovery, now: now, seed: 1).map(\.id), ["ok"])
        XCTAssertEqual(MusicRecommendationRanker.select(songs, mode: .rediscovery, now: now, seed: 1).map(\.id), ["known"])
    }
    func testDiversityAndRecordingDeduplication() {
        let songs = (0..<20).map { C(id: "a\($0)", title: "A\($0)", artist: "A", genres: ["Pop"], affinity: 20) }
            + (0..<8).map { C(id: "b\($0)", title: "B\($0)", artist: "B\($0)", genres: ["Jazz"], affinity: 10) }
            + [C(id: "copy1", title: "Same", artist: "C", recordingID: "abc"), C(id: "copy2", title: "Another edition", artist: "D", recordingID: "ABC")]
        let picked = MusicRecommendationRanker.select(songs, mode: .mix, now: now, seed: 4)
        XCTAssertLessThanOrEqual(picked.filter { $0.artist == "A" }.count, 2)
        XCTAssertEqual(picked.map(\.identity).count, Set(picked.map(\.identity)).count)
        XCTAssertEqual(picked.map(\.id), MusicRecommendationRanker.select(songs.reversed(), mode: .mix, now: now, seed: 4).map(\.id))
        XCTAssertTrue(MusicRecommendationRanker.select(songs, mode: .mix, now: now, seed: 4, excluding: Set(picked.map(\.identity))).allSatisfy { !Set(picked.map(\.identity)).contains($0.identity) })
    }
    func testAlternateEditionsShareNegativeAndHistorySignals() {
        let songs = [C(id: "disliked", title: "Original", artist: "A", disliked: true, recordingID: "first"),
                     C(id: "copy", title: "Reissue", artist: "A", recordingID: "FIRST"),
                     C(id: "recent", title: "Recent", artist: "B", recentlyPlayed: true, recordingID: "second"),
                     C(id: "recent-copy", title: "Edition", artist: "B", recordingID: "SECOND"),
                     C(id: "known", title: "Saved", artist: "C", known: true, recordingID: "third"),
                     C(id: "known-copy", title: "Remastered", artist: "C", recordingID: "THIRD")]
        XCTAssertTrue(MusicRecommendationRanker.select(songs, mode: .discovery, now: now, seed: 1).isEmpty)
        XCTAssertEqual(MusicRecommendationRanker.select(songs, mode: .mix, now: now, seed: 1).count, 1)
    }
    func testReusingCandidatePoolKeepsEachShelfIndependent() {
        let songs = [C(id: "fresh", title: "Fresh", artist: "A", releaseDate: now, recordingID: "fresh"),
                     C(id: "new-to-user", title: "Other", artist: "B"),
                     C(id: "saved", title: "Saved", artist: "C", known: true, playable: false, recordingID: "REC"),
                     C(id: "edition", title: "Edition", artist: "C", recordingID: "rec"),
                     C(id: "disliked", title: "Disliked", artist: "D", disliked: true, playable: false, recordingID: "blocked"),
                     C(id: "other-edition", title: "Another", artist: "D", recordingID: "BLOCKED")]
        let pool = MusicRecommendationRanker.CandidatePool(songs, now: now, seed: 1)
        let fresh = pool.select(mode: .newReleases)
        XCTAssertEqual(fresh.map(\.id), ["fresh"])
        XCTAssertEqual(pool.select(mode: .discovery, excluding: Set(fresh.map(\.identity))).map(\.id), ["new-to-user"])
        XCTAssertEqual(pool.select(mode: .rediscovery).map(\.id), ["edition"])
        XCTAssertEqual(pool.select(mode: .newReleases).map(\.id), fresh.map(\.id))
        XCTAssertTrue(pool.select(mode: .mix, limit: 0).isEmpty)
    }
    func testRelevantSongsAndGenreDiversityWinOverUnrelatedTracks() {
        let songs = [C(id: "related1", title: "One", artist: "A", genres: ["Pop"], affinity: 12),
                     C(id: "related2", title: "Two", artist: "B", genres: ["Pop"], affinity: 12),
                     C(id: "variety", title: "Three", artist: "C", genres: ["Jazz"], affinity: 12),
                     C(id: "unrelated", title: "Four", artist: "D", genres: ["Metal"], affinity: 0)]
        let selected = MusicRecommendationRanker.select(songs, mode: .mix, now: now, seed: 9, limit: 3)
        XCTAssertFalse(selected.contains { $0.id == "unrelated" })
        XCTAssertTrue(selected.contains { $0.id == "variety" })
    }
    func testLibraryCatalogAliasesKeepHistoryAcrossTitleChanges() {
        let data = Data(#"{"data":[{"id":"i.first","type":"library-songs","relationships":{"catalog":{"data":[{"id":"123","type":"songs"}]}}},{"id":"i.second","type":"library-songs","attributes":{"playParams":{"catalogId":"456"}}},{"id":"i.imported","type":"library-songs"}]}"#.utf8)
        XCTAssertEqual(MusicHistoryResources.catalogSongAliases(in: data), ["i.first": "123", "i.second": "456"])
        XCTAssertTrue(MusicHistoryResources.catalogSongAliases(in: Data("invalid".utf8)).isEmpty)
    }
    func testReplayAndHeavyRotationResourceShapes() {
        let data = Data(#"{"data":[{"id":"2026","type":"music-summaries","views":{"top-songs":{"data":[{"id":"summary","type":"song-period-summaries","relationships":{"song":{"data":[{"id":"123","type":"songs"}]}}}]},"top-artists":{"data":[{"id":"period","type":"artist-period-summaries","relationships":{"artist":{"data":[{"id":"456","type":"artists"}]}}}]}}},{"id":"789","type":"albums"},{"id":"123","type":"songs"}]}"#.utf8)
        let refs = MusicHistoryResources.references(in: data)
        XCTAssertEqual(Set(refs.map(\.id)), ["123", "456", "789"])
        XCTAssertEqual(refs.count, 3)
        XCTAssertTrue(MusicHistoryResources.references(in: Data("{}".utf8)).isEmpty)
    }
}
