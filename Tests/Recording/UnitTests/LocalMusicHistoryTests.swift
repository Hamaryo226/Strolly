import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class LocalMusicHistoryTests: XCTestCase {
    func testRecommendationHistoryKeepsTheNewestSixThousandCompletedPlays() throws {
        let container = try makeContainer()
        let writer = container.mainContext
        let statuses: [TrackPlayStatus] = [.processed, .failed, .pending]
        for index in 0..<6_005 {
            insert(index, status: statuses[index % statuses.count], in: writer)
        }
        insert(6_005, status: .playing, in: writer)
        insert(6_006, status: .discarded, in: writer)
        try writer.save()

        var plays: [LocalMusicHistory.RecommendationPlay] = []
        var history = MusicRecommendationHistory(now: date(for: 6_004))
        try LocalMusicHistory.forEachRecommendationPlay(in: ModelContext(container)) { play in
            plays.append(play)
            history.record(play)
        }
        XCTAssertEqual(plays.map(\.trackID), (5..<6_005).reversed().map(String.init))
        XCTAssertEqual(plays.first, .init(trackID: "6004", title: "曲 6004", artist: "アーティスト",
                                          observedAt: date(for: 6_004)))
        let summary = history.finish()
        XCTAssertEqual(summary.trackIDs, (5_980...6_004).reversed().map(String.init))
        XCTAssertEqual(summary.knownKeys.count, 6_000)
    }

    func testRecentAlbumsFilterEstimatesAndLegacySourcesAfterTakingTwoHundredPlays() throws {
        let container = try makeContainer()
        let writer = container.mainContext
        for index in 0..<202 {
            let play = insert(index, status: .processed, in: writer)
            if index == 201 { play.isEstimated = true }
            if index == 200 { play.sourceRaw = "legacy" }
            if index == 199 {
                play.album = "アルバム"
                play.artworkURL = URL(string: "https://example.com/cover.jpg")
            }
        }
        insert(202, status: .discarded, in: writer)
        try writer.save()

        let plays = try LocalMusicHistory.recentAlbumPlays(in: ModelContext(container))
        XCTAssertEqual(plays.map(\.trackID), (2..<200).reversed().map(String.init))
        XCTAssertEqual(plays.first, .init(trackID: "199", title: "アルバム", artist: "アーティスト",
                                          artworkURL: URL(string: "https://example.com/cover.jpg")))
        XCTAssertEqual(plays.last?.title, "曲 2")
    }

    #if DEBUG
    func testDemoQueueFindsTwentyDistinctArtworkTracksAcrossHistoryPages() throws {
        let container = try makeContainer()
        let writer = container.mainContext
        let cover = URL(string: "https://example.com/cover.jpg")!
        for index in 0..<30 {
            let play = insert(index, status: .processed, in: writer)
            play.artworkURL = cover
            if index >= 25 { play.observedAt = date(for: 100) }
            play.playID = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
        }
        for index in 100..<180 {
            let play = insert(index, status: .discarded, in: writer)
            play.artworkURL = cover
            play.trackID = "repeat"
            play.observedAt = date(for: 100)
            play.playID = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!
        }
        let newerWithoutArt = insert(180, status: .processed, in: writer)
        newerWithoutArt.trackID = "repeat"
        try writer.save()

        let tracks = try LocalMusicHistory.demoPlaybackTracks(in: ModelContext(container), durationMs: 30_000)
        XCTAssertEqual(tracks.map(\.id), ["repeat"] + (11..<30).reversed().map(String.init))
        XCTAssertEqual(tracks.first?.title, "曲 179")
        XCTAssertTrue(tracks.allSatisfy { $0.artworkURL == cover && $0.durationMs == 30_000 })
    }

    func testDemoQueueIncludesPendingChangesInTheCallingContext() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let cover = URL(string: "https://example.com/cover.jpg")!
        let updated = insert(1, status: .processed, in: context)
        let deleted = insert(2, status: .processed, in: context)
        updated.artworkURL = cover
        deleted.artworkURL = cover
        try context.save()

        updated.title = "変更後"
        context.delete(deleted)
        insert(3, status: .playing, in: context).artworkURL = cover

        let tracks = try LocalMusicHistory.demoPlaybackTracks(in: context, durationMs: 30_000)
        XCTAssertEqual(tracks.map(\.id), ["3", "1"])
        XCTAssertEqual(tracks.last?.title, "変更後")
    }
    #endif

    func testRefillHistoryKeepsExclusionsAndReloadsAfterDeletion() throws {
        let container = try makeContainer()
        let writer = container.mainContext
        for index in 0..<84 { insert(index, status: .processed, in: writer) }
        let libraryTrack = insert(84, status: .processed, in: writer)
        libraryTrack.trackID = "l.library"
        libraryTrack.title = "Same Song"
        libraryTrack.artist = "Ａｒｔｉｓｔ"
        insert(85, status: .failed, in: writer)
        insert(86, status: .pending, in: writer)
        try writer.save()

        let history = try LocalMusicHistory.refillHistory(in: ModelContext(container), includingArtists: true)
        XCTAssertEqual(history.trackIDs, Set((5..<84).map(String.init) + ["l.library"]))
        XCTAssertEqual(history.artists.map(\.trackID), (5..<84).reversed().map(String.init))
        XCTAssertTrue(history.recordingNames.contains("samesong|artist"))

        let exclusions = try LocalMusicHistory.refillHistory(in: ModelContext(container), includingArtists: false)
        XCTAssertTrue(exclusions.artists.isEmpty)
        XCTAssertEqual(exclusions.trackIDs, history.trackIDs)
        XCTAssertEqual(exclusions.recordingNames, history.recordingNames)

        writer.delete(libraryTrack)
        try writer.save()
        let refreshed = try LocalMusicHistory.refillHistory(in: ModelContext(container), includingArtists: false)
        XCTAssertEqual(refreshed.trackIDs, Set((4..<84).map(String.init)))
        XCTAssertFalse(refreshed.recordingNames.contains("samesong|artist"))
    }

    func testRecommendationSummaryPreservesTimeBoundariesAndLatestPlay() {
        let now = date(for: 6_004)
        var history = MusicRecommendationHistory(now: now)
        for (id, title, artist, days) in [
            ("9", "Future", "Future Artist", -1.0),
            ("1", "Same Song", "Ａ", 0.0),
            ("2", "Within Two Weeks", "B", 13.5),
            ("3", "Exactly Two Weeks", "C", 14.0),
            ("4", "Same Song", "a", 30.0),
            ("5", "Earlier", "C", 180.0),
        ] {
            history.record(.init(trackID: id, title: title, artist: artist, observedAt: now.addingTimeInterval(-days * 86400)))
        }

        let summary = history.finish()
        let recentWeight = 6 / sqrt(3.0)
        XCTAssertEqual(summary.trackIDs, ["9", "1", "2", "3", "4", "5"])
        XCTAssertEqual(summary.seeds, ["Ａ", "a", "C"])
        XCTAssertEqual(summary.recentKeys, ["samesong|a", "withintwoweeks|b"])
        XCTAssertEqual(summary.knownKeys, ["samesong|a", "withintwoweeks|b", "exactlytwoweeks|c", "earlier|c"])
        XCTAssertEqual(summary.lastPlayed["samesong|a"], now)
        XCTAssertEqual(summary.names["a"], "a")
        XCTAssertEqual(summary.artists["a"], recentWeight + 5)
        XCTAssertEqual(summary.artists["c"], recentWeight + 4)
    }

    func testTrackLimitStillExcludesOverflowFromMoreRecentPeriods() {
        let now = date(for: 6_004)
        var history = MusicRecommendationHistory(now: now)
        for (ids, age) in [(Array(1...30), 1), ([29] + Array(31...60), 30), ([60, 1, 61], 180)] {
            for id in ids {
                history.record(.init(trackID: String(id), title: "Track \(id)", artist: "Artist",
                                     observedAt: now.addingTimeInterval(-Double(age) * 86400)))
            }
        }
        let summary = history.finish()
        XCTAssertEqual(summary.trackIDs, (Array(1...25) + Array(31...55) + [61]).map(String.init))
        XCTAssertTrue(summary.knownKeys.contains("track60|artist"))
    }

    func testTiedArtistsUseTheMostRecentPlayAndThenName() {
        let now = date(for: 6_004)
        var history = MusicRecommendationHistory(now: now)
        history.record(.init(trackID: "1", title: "Latest", artist: "Bravo", observedAt: now))
        history.record(.init(trackID: "2", title: "Same Time", artist: "Alpha", observedAt: now))
        history.record(.init(trackID: "3", title: "Earlier", artist: "Aardvark", observedAt: now.addingTimeInterval(-1)))
        XCTAssertEqual(history.finish().seeds, ["Alpha"])
    }

    func testVeryOldFiniteDateCanStillBeClassified() {
        let now = date(for: 6_004)
        var history = MusicRecommendationHistory(now: now)
        let earliest = Date(timeIntervalSinceReferenceDate: -.greatestFiniteMagnitude)
        history.record(.init(trackID: "123", title: "Old Song", artist: "Artist", observedAt: earliest))
        let summary = history.finish()
        XCTAssertEqual(summary.trackIDs, ["123"])
        XCTAssertEqual(summary.artists["artist"], 4)
        XCTAssertTrue(summary.recentKeys.isEmpty)
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: [.init(schema: schema, isStoredInMemoryOnly: true)])
    }

    private func date(for index: Int) -> Date { Date(timeIntervalSince1970: 1_790_000_000 + Double(index)) }

    @discardableResult
    private func insert(_ index: Int, status: TrackPlayStatus, in context: ModelContext) -> TrackPlayRecord {
        let track = TrackInfo(id: String(index), title: "曲 \(index)", artist: "アーティスト", durationMs: 180_000)
        let record = TrackPlayRecord(playID: UUID(), track: track, observedAt: date(for: index))
        record.status = status
        context.insert(record)
        return record
    }
}
