import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class RecordedSongSearchTests: XCTestCase {
    func testSearchPreservesLimitsOrderingAndDayBoundaries() throws {
        try withStore { container in
            let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
            let end = start + 86400
            let context = container.mainContext
            let plays = (0..<35).map { index in
                insert("Track \(index)", artist: index.isMultiple(of: 2) ? "Orchestra" : "Other",
                       observedAt: start + Double(index), in: context)
            }
            let pending = insert("Track pending", observedAt: start + 35, in: context)
            pending.status = .pending
            _ = insert("At the next day", observedAt: end, in: context)
            _ = insert("Before the day", observedAt: start - 1, in: context)
            try context.save()

            let text = try RecordedSongSearch.read(.text("track"), in: container)
            XCTAssertEqual(text.map(\.id), Array(plays.suffix(30).reversed().map(\.playID)))
            let artist = try RecordedSongSearch.read(.text("orchestra"), in: container)
            XCTAssertEqual(artist.map(\.id), plays.filter { $0.artist == "Orchestra" }.reversed().map(\.playID))
            let suggested = try RecordedSongSearch.read(.suggested, in: container)
            XCTAssertEqual(suggested.first?.title, "At the next day")
            XCTAssertEqual(suggested.dropFirst().map(\.id), plays.suffix(19).reversed().map(\.playID))
            let day = try RecordedSongSearch.read(.day(DateInterval(start: start, end: end)), in: container)
            XCTAssertEqual(day.map(\.id), plays.map(\.playID))
            let identifiers = try RecordedSongSearch.read(.identifiers([plays[3].playID, pending.playID]), in: container)
            XCTAssertEqual(identifiers.map(\.id), [plays[3].playID])
        }
    }

    func testSearchUsesCurrentRouteWhenStoredMidpointIsStale() throws {
        try withStore { container in
            let observedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
            let context = container.mainContext
            let play = insert("Track", observedAt: observedAt, in: context)
            play.startedAt = observedAt - 10
            play.processedAt = observedAt + 20
            let oldRoute = try route(at: observedAt, latitude: 35)
            var points = SpotlightRoutePoints()
            _ = points.point(for: play.playID, data: try JSONEncoder().encode(oldRoute), revision: play.processedAt)
            points.save(in: container)
            let restored = try route(at: observedAt, latitude: 36)
            play.storeRoute(try JSONEncoder().encode(restored), decoded: restored)
            try context.save()

            let match = try XCTUnwrap(RecordedSongSearch.read(.identifiers([play.playID]), in: container).first)
            XCTAssertEqual(match.point?.latitude, 36)
            XCTAssertEqual(match.heardAt, play.startedAt)
            XCTAssertEqual(SpotlightRoutePoints.load(in: container).matching(play.playID, revision: play.processedAt)?.point?.latitude, 35)

            let secondRestore = try route(at: observedAt, latitude: 37)
            play.storeRoute(try JSONEncoder().encode(secondRestore), decoded: secondRestore)
            try context.save()
            XCTAssertEqual(try RecordedSongSearch.read(.text("Track"), in: container).first?.point?.latitude, 37)

            play.storeRoute(nil, decoded: nil)
            try context.save()
            XCTAssertNil(try RecordedSongSearch.read(.suggested, in: container).first?.point)
        }
    }

    func testDayAndIdentifierSearchReturnAllMatchingRowsAcrossBatches() throws {
        try withStore { container in
            let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
            let context = container.mainContext
            let plays = (0..<150).reversed().map { index in
                insert("Track \(index)", observedAt: start + Double(index), in: context)
            }
            let pending = insert("Track pending", observedAt: start + 50, in: context)
            pending.status = .pending
            try context.save()

            let day = try RecordedSongSearch.read(.day(DateInterval(start: start, end: start + 150)), in: container)
            XCTAssertEqual(day.map(\.id), plays.reversed().map(\.playID))

            let requested = plays.map(\.playID) + [pending.playID, UUID(), plays[0].playID]
            let identifiers = try RecordedSongSearch.read(.identifiers(requested), in: container)
            XCTAssertEqual(identifiers.count, plays.count)
            XCTAssertEqual(Set(identifiers.map(\.id)), Set(plays.map(\.playID)))
        }
    }

    private func insert(_ title: String, artist: String = "Artist", observedAt: Date, in context: ModelContext) -> TrackPlayRecord {
        let track = TrackInfo(id: title, title: title, artist: artist, durationMs: 20_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: observedAt)
        play.status = .processed
        context.insert(play)
        return play
    }

    private func route(at start: Date, latitude: Double) throws -> PlayRoute {
        let end = start + 20
        return try RouteSlicer().slice(runs: [PlayRun(songStartMs: 0, songEndMs: 20_000, wallStart: start, wallEnd: end)], locations: [
            TimedCoordinate(timestamp: start, coordinate: GeoPoint(latitude: latitude, longitude: 139)),
            TimedCoordinate(timestamp: end, coordinate: GeoPoint(latitude: latitude, longitude: 139.001)),
        ])
    }

    private func withStore(_ body: (ModelContainer) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let configuration = ModelConfiguration(schema: schema, url: folder.appendingPathComponent("history.store"))
        try body(ModelContainer(for: schema, configurations: configuration))
    }
}
