import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class HomeListeningHistoryTests: XCTestCase {
    func testNewPlayAndDistanceCorrectionMatchAFullReload() throws {
        let fixture = try Fixture()
        let morning = fixture.insert("A", trackID: "library-a", offset: -30, artwork: "a")
        fixture.insert("A", trackID: "12", offset: -60)
        fixture.insert("B", trackID: "13", offset: -90)
        for index in 0..<210 {
            fixture.insert(index.isMultiple(of: 2) ? "Earlier A" : "Earlier B", trackID: "old-\(index)",
                           offset: -800_000 - Double(index))
        }
        try fixture.context.save()
        let initial = try fixture.load()

        morning.distanceMeters = 121.25
        let newest = fixture.insert("A", trackID: "14", offset: -1, artwork: "new")
        try fixture.context.save()
        let updated = try XCTUnwrap(initial.updating([newest.playID, morning.playID], in: fixture.reader,
                                                     today: fixture.today, now: fixture.now))
        assertSame(updated, try fixture.load())
        XCTAssertEqual(updated.todayCount, 4)
        XCTAssertEqual(updated.todayDistance, 151.25)
        XCTAssertEqual(updated.topArtist?.trackID, "14")
        XCTAssertEqual(updated.recent.first?.first.title, "14")
        XCTAssertEqual(updated.recent.first?.first.album, "Album")
        XCTAssertEqual(updated.recent.first?.count, 3)
        XCTAssertEqual(updated.artistNames, "A、B、Earlier A、Earlier B")
    }

    func testAdvancingTheWeekCannotKeepAnExpiredArtistInTheWeeklyTotals() throws {
        let fixture = try Fixture()
        fixture.insert("Today", trackID: "1", offset: -20)
        fixture.insert("Expiring", trackID: "2", offset: -604_800)
        fixture.insert("Expiring", trackID: "3", offset: -604_799)
        try fixture.context.save()
        let initial = try fixture.load()
        XCTAssertEqual(initial.topArtist?.name, "Expiring")

        let now = fixture.now + 2
        let refreshed = try XCTUnwrap(initial.updating([], in: fixture.reader, today: fixture.today, now: now))
        assertSame(refreshed, try fixture.load(now: now))
        XCTAssertEqual(refreshed.topArtist?.name, "Today")
        XCTAssertEqual(refreshed.recent.count, 2)
        XCTAssertNil(try refreshed.updating([], in: fixture.reader, today: fixture.today, now: fixture.now))
        XCTAssertNil(try refreshed.updating([], in: fixture.reader, today: fixture.today + 86_400, now: now))
    }

    func testAppliesTiedInsertionsAndFallsBackWhenAPlayDisappears() throws {
        let fixture = try Fixture()
        let original = fixture.insert("Original", trackID: "1", offset: -10, playID: playID(2))
        try fixture.context.save()
        let initial = try fixture.load()

        let olderID = fixture.insert("Same time", trackID: "2", offset: -10, playID: playID(1))
        let newerID = fixture.insert("Newest", trackID: "3", offset: -10, playID: playID(3))
        try fixture.context.save()
        let updated = try XCTUnwrap(initial.updating([olderID.playID, newerID.playID], in: fixture.reader,
                                                    today: fixture.today, now: fixture.now))
        assertSame(updated, try fixture.load())
        XCTAssertEqual(updated.recent.map(\.id), [newerID.playID, original.playID, olderID.playID])
        XCTAssertEqual(updated.topArtist?.name, "Newest")

        let removedID = original.playID
        fixture.context.delete(original)
        try fixture.context.save()
        XCTAssertNil(try updated.updating([removedID], in: fixture.reader, today: fixture.today, now: fixture.now))
        XCTAssertEqual(try fixture.load().recent.map(\.id), [newerID.playID, olderID.playID])
    }

    func testLoadsAGroupOfEqualTimestampsAcrossTheReadBoundary() throws {
        let fixture = try Fixture()
        for index in 1...250 {
            fixture.insert("Newer", trackID: "newer-\(index)", offset: -Double(index))
        }
        for index in 0..<270 {
            fixture.insert("Same time", trackID: "tie-\(index)", offset: -500)
        }
        for index in 1...8 {
            fixture.insert("Older", trackID: "older-\(index)", offset: -500 - Double(index))
        }
        try fixture.context.save()
        let loaded = try fixture.load()
        XCTAssertEqual(loaded.todayCount, 528)
        XCTAssertEqual(loaded.todayDistance, 5_280)
        XCTAssertEqual(loaded.topArtist?.name, "Same time")
        XCTAssertEqual(loaded.topArtist?.count, 270)
        XCTAssertEqual(loaded.recent.first?.first.title, "newer-1")
        XCTAssertEqual(loaded.recent.first?.count, 12)
    }

    func testLargeTiedGroupRetainsAllProcessedPlaysAndKeepsItsNewestPreview() throws {
        let fixture = try Fixture()
        let count = 4_350
        for index in (0..<count).reversed() {
            fixture.insert("Imported", trackID: "tie-\(index)", offset: -500, playID: playID(index))
        }
        let pending = fixture.insert("Pending", trackID: "pending", offset: -500, playID: playID(count))
        pending.status = .pending
        fixture.insert("Rest of today", trackID: "earlier", offset: -800)
        fixture.insert("At weekly cutoff", trackID: "week", offset: -604_800)
        fixture.insert("Before weekly cutoff", trackID: "old", offset: -604_801)
        try fixture.context.save()

        let loaded = try fixture.load()
        XCTAssertEqual(loaded.todayCount, count + 1)
        XCTAssertEqual(loaded.todayDistance, Double(count + 1) * 10)
        XCTAssertEqual(loaded.topArtist?.count, count)
        XCTAssertEqual(loaded.topArtist?.trackID, "tie-\(count - 1)")
        XCTAssertEqual(loaded.artistNames, "Imported、Rest of today、At weekly cutoff")
        XCTAssertEqual(loaded.recent.first?.id, playID(count - 1))
        XCTAssertEqual(loaded.recent.first?.count, 12)
    }

    private func playID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", index))!
    }

    private func assertSame(_ lhs: HomeListeningHistory, _ rhs: HomeListeningHistory,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lhs.todayCount, rhs.todayCount, file: file, line: line)
        XCTAssertEqual(lhs.todayDistance, rhs.todayDistance, file: file, line: line)
        XCTAssertEqual(lhs.artistNames, rhs.artistNames, file: file, line: line)
        XCTAssertEqual(lhs.topArtist?.name, rhs.topArtist?.name, file: file, line: line)
        XCTAssertEqual(lhs.topArtist?.count, rhs.topArtist?.count, file: file, line: line)
        XCTAssertEqual(lhs.topArtist?.artworkURL, rhs.topArtist?.artworkURL, file: file, line: line)
        XCTAssertEqual(lhs.topArtist?.trackID, rhs.topArtist?.trackID, file: file, line: line)
        XCTAssertEqual(lhs.recent.map(\.id), rhs.recent.map(\.id), file: file, line: line)
        XCTAssertEqual(lhs.recent.map(\.count), rhs.recent.map(\.count), file: file, line: line)
        XCTAssertEqual(lhs.recent.map(\.first.artworkURL), rhs.recent.map(\.first.artworkURL), file: file, line: line)
    }

    @MainActor
    private struct Fixture {
        let container: ModelContainer
        let now = Date(timeIntervalSinceReferenceDate: 817_785_600)
        var today: Date { now - 43_200 }
        var context: ModelContext { container.mainContext }
        var reader: ModelContext { ModelContext(container) }

        init() throws {
            let schema = Schema(PersistenceSchema.models)
            container = try ModelContainer(for: schema, configurations: [.init(schema: schema, isStoredInMemoryOnly: true)])
        }

        @discardableResult
        func insert(_ artist: String, trackID: String, offset: TimeInterval, artwork: String? = nil,
                    playID: UUID = UUID()) -> TrackPlayRecord {
            let track = TrackInfo(id: trackID, title: trackID, artist: artist, album: "Album", durationMs: 100_000,
                                  artworkURL: artwork.flatMap { URL(string: "https://example.com/\($0).jpg") })
            let row = TrackPlayRecord(playID: playID, track: track, observedAt: now + offset)
            row.status = .processed
            row.distanceMeters = 10
            context.insert(row)
            return row
        }

        func load(now: Date? = nil) throws -> HomeListeningHistory {
            try HomeListeningHistory.load(in: reader, today: today, now: now ?? self.now)
        }
    }
}
