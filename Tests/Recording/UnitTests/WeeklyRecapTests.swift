import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class WeeklyRecapTests: XCTestCase {
    func testSummaryAndRoutesUseTheSamePlaysAndPreserveRouteOrderAcrossBatches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let configuration = ModelConfiguration(schema: schema, url: folder.appendingPathComponent("recap.store"))
        let container = try ModelContainer(for: schema, configurations: configuration)
        let writer = container.mainContext
        let start = RecapPeriod.week.start(of: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let end = RecapPeriod.week.end(from: start)

        for index in 0..<260 {
            insert("first", at: start + Double(index), in: writer)
        }
        insert("second", at: start + 300, latitude: 36, in: writer)
        insert("first", at: start + 400, latitude: 35, in: writer)
        insert("third", at: start + 500, latitude: 37, in: writer)
        insert("first", at: start + 600, in: writer).routeData = Data("invalid route".utf8)
        insert("excluded", at: start + 700, latitude: 38, in: writer).status = .pending
        insert("before", at: start - 1, latitude: 39, in: writer)
        insert("after", at: end, latitude: 40, in: writer)
        try writer.save()

        let (recap, routes) = try WeeklyRecap.load(period: .week, start: start, context: ModelContext(container))
        XCTAssertEqual(recap.songCount, 264)
        XCTAssertEqual(recap.uniqueSongCount, 3)
        XCTAssertEqual(recap.walkDays, 1)
        XCTAssertEqual(recap.distanceMeters, 2_640)
        XCTAssertEqual(recap.topSongs.first?.trackID, "first")
        XCTAssertEqual(recap.topSongs.first?.count, 262)
        XCTAssertEqual(recap.topArtists.first?.count, 264)

        insert("first", at: start + 900, latitude: 41, in: writer)
        try writer.save()
        let lines = try routes.load(in: ModelContext(container))
        XCTAssertEqual(lines, [35.0, 36, 37].map { latitude in
            [GeoPoint(latitude: latitude, longitude: 139), GeoPoint(latitude: latitude, longitude: 139.01)]
        })
    }

    func testPeriodUpdateDistinguishesGeometrySummaryAndUnrelatedChanges() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let writer = container.mainContext
        let start = RecapPeriod.week.start(of: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let end = RecapPeriod.week.end(from: start)
        let existing = insert("first", at: start + 200, latitude: 35, in: writer)
        let outside = insert("outside", at: end, latitude: 37, in: writer)
        let pending = insert("pending", at: start + 300, latitude: 38, in: writer)
        pending.status = .pending
        try writer.save()
        let first = try WeeklyRecap.load(period: .week, start: start, context: ModelContext(container))

        func impact(summary: Set<UUID>?, map: Set<UUID>?) throws -> WeeklyRecap.RouteSource.Update {
            try first.routes.updateNeeded(summaryChanges: summary, mapChanges: map, in: ModelContext(container))
        }
        XCTAssertEqual(try impact(summary: [outside.playID, pending.playID], map: [outside.playID]), .unchanged)
        XCTAssertEqual(try impact(summary: [], map: nil), .routes)
        XCTAssertEqual(try impact(summary: nil, map: []), .recap)

        existing.routeData = outside.routeData
        try writer.save()
        XCTAssertEqual(try impact(summary: [outside.playID], map: [existing.playID, outside.playID]), .routes)
        XCTAssertEqual(try first.routes.load(in: ModelContext(container)).first?.first?.latitude, 37)
        XCTAssertEqual(first.recap.distanceMeters, 10)

        let added = insert("first", at: start, latitude: 39, in: writer)
        try writer.save()
        XCTAssertEqual(try impact(summary: [added.playID], map: [added.playID]), .recap)
        let next = try WeeklyRecap.load(period: .week, start: start, context: ModelContext(container))
        XCTAssertEqual(next.recap.songCount, 2)
        XCTAssertEqual(next.recap.distanceMeters, 20)
        XCTAssertEqual(Set(try next.routes.load(in: ModelContext(container)).compactMap { $0.first?.latitude }), [37, 39])

        let removed = existing.playID
        writer.delete(existing)
        try writer.save()
        XCTAssertEqual(try impact(summary: [removed], map: [removed]), .recap)
    }

    func testRouteUpdateReplacesSegmentsAndReusesUnchangedDrawing() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let writer = container.mainContext
        let start = RecapPeriod.week.start(of: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let first = insert("first", at: start + 1, latitude: 35, in: writer)
        let second = insert("second", at: start + 2, latitude: 36, in: writer)
        let third = insert("third", at: start + 3, in: writer)
        let fourth = insert("fourth", at: start + 4, latitude: 38, in: writer)
        try writer.save()
        let source = try WeeklyRecap.load(period: .week, start: start, context: ModelContext(container)).routes
        let initial = try source.geometry(in: ModelContext(container))

        first.routeData = routeData(latitudes: [34, 34.5])
        second.routeData = Data("invalid route".utf8)
        third.routeData = routeData(latitudes: [37])
        try writer.save()
        let changed: Set<UUID> = [first.playID, second.playID, third.playID]
        let updated = try source.geometry(updating: initial, changes: changed, in: ModelContext(container))
        XCTAssertNotEqual(updated.id, initial.id)
        XCTAssertEqual(updated.lines.compactMap { $0.first?.latitude }, [34, 34.5, 37, 38])
        XCTAssertEqual(updated.lines, try source.load(in: ModelContext(container)))

        let same = try source.geometry(updating: updated, changes: changed.union([UUID()]), in: ModelContext(container))
        XCTAssertEqual(same.id, updated.id)
        XCTAssertEqual(same.lines, updated.lines)

        fourth.routeData = nil
        try writer.save()
        let refreshed = try source.geometry(updating: same, changes: nil, in: ModelContext(container))
        XCTAssertEqual(refreshed.lines.compactMap { $0.first?.latitude }, [34, 34.5, 37])
    }

    func testRouteUpdateReordersSurvivingPlaysAndLoadsNewOnes() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let writer = container.mainContext
        let start = RecapPeriod.week.start(of: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let first = insert("first", at: start + 20, latitude: 35, in: writer)
        let removed = insert("removed", at: start + 30, latitude: 36, in: writer)
        _ = insert("third", at: start + 40, latitude: 37, in: writer)
        _ = insert("first", at: start + 50, latitude: 38, in: writer)
        try writer.save()
        let original = try WeeklyRecap.load(period: .week, start: start, context: ModelContext(container))
        let previous = try original.routes.geometry(in: ModelContext(container))
        let removedID = removed.playID

        insert("third", at: start + 10, latitude: 39, in: writer)
        first.routeData = routeData(latitudes: [34])
        writer.delete(removed)
        try writer.save()
        let recap = try WeeklyRecap.load(period: .week, start: start, context: ModelContext(container))
        let updated = try recap.routes.geometry(updating: previous, changes: [first.playID, removedID], in: ModelContext(container))
        XCTAssertEqual(recap.recap.songCount, 4)
        XCTAssertEqual(updated.lines, try recap.routes.load(in: ModelContext(container)))
        XCTAssertEqual(updated.lines.compactMap { $0.first?.latitude }, [39, 37, 34, 38])
    }

    @discardableResult
    private func insert(_ id: String, at date: Date, latitude: Double? = nil, in context: ModelContext) -> TrackPlayRecord {
        let track = TrackInfo(id: id, title: id, artist: "Artist", durationMs: 20_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: date)
        play.status = .processed
        play.distanceMeters = 10
        if let latitude { play.routeData = routeData(latitudes: [latitude]) }
        context.insert(play)
        return play
    }

    private func routeData(latitudes: [Double]) -> Data {
        let segments = latitudes.map { latitude in
            """
                {"songStartMs":0,"songEndMs":20000,"points":[
                 {"timestamp":800000000,"coordinate":{"latitude":\(latitude),"longitude":139}},
                 {"timestamp":800000020,"coordinate":{"latitude":\(latitude),"longitude":139.01}}
                ]}
                """
        }.joined(separator: ",")
        return Data("{\"hasApproximateEdges\":false,\"segments\":[\(segments)]}".utf8)
    }
}
