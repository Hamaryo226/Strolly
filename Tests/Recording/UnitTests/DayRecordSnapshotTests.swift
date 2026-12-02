import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class DayRecordSnapshotTests: XCTestCase {
    func testPreviewReplayAndGPXUseTheSameRecordsAndKeepOriginalSegments() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let store = container.mainContext
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 800_000_000))
        let routeStart = day + 600
        let fixtures = Fixture(context: store)
        fixtures.insert("No route", at: day + 10)
        fixtures.insert("Unreadable", at: day + 20).routeData = Data("invalid".utf8)
        let first = fixtures.insert("A & B", at: day + 30)
        let start = routeStart
        let samples = (0...5).map { index in
            TimedCoordinate(timestamp: start + Double(index * 10),
                            coordinate: .init(latitude: 35, longitude: 139 + Double(index) * 0.001))
        }
        let runs = [PlayRun(songStartMs: 0, songEndMs: 20_000, wallStart: start, wallEnd: start + 20),
                    PlayRun(songStartMs: 20_000, songEndMs: 40_000, wallStart: start + 30, wallEnd: start + 50)]
        var recordedRoute = try RouteSlicer().slice(runs: runs, locations: samples)
        // 古いデータの区間が時刻順でなくても、写真と再生は時刻順の点を使う。
        recordedRoute.segments.reverse()
        let data = try JSONEncoder().encode(recordedRoute)
        first.routeData = data
        let singleton = fixtures.insert("One point per segment", at: day + 40)
        var sparseRoute = recordedRoute
        for index in sparseRoute.segments.indices { sparseRoute.segments[index].points = [sparseRoute.segments[index].points[0]] }
        singleton.routeData = try JSONEncoder().encode(sparseRoute)
        let pending = fixtures.insert("Pending", at: day + 45)
        pending.routeData = data
        pending.status = .pending
        fixtures.insert("Yesterday", at: day - 1).routeData = data
        try store.save()

        let reader = ModelContext(container)
        let snapshot = try DayRecordSnapshot.load(day: day, in: reader)
        XCTAssertEqual(snapshot.plays.map(\.title), ["No route", "Unreadable", "A & B", "One point per segment"])

        let previews = try snapshot.mapRoutes(day: day, in: reader)
        XCTAssertEqual(previews.map(\.id), [first.playID, singleton.playID])
        XCTAssertEqual(previews.map(\.colorIndex), [2, 3])
        let firstPreview = try XCTUnwrap(previews.first)
        XCTAssertEqual(firstPreview.timeRange, start...(start + 50))
        XCTAssertEqual(firstPreview.lines.count, 2)
        XCTAssertEqual(previews.last?.lines.count, 0)

        let replay = try snapshot.replayItems(day: day, in: reader)
        XCTAssertEqual(replay.map(\.play.playID), previews.map(\.id))
        XCTAssertEqual(replay.map(\.colorIndex), previews.map(\.colorIndex))
        XCTAssertEqual(replay.first?.points, samples)
        XCTAssertEqual(try DayRecordSnapshot.routePoints(for: first.playID, in: reader), samples)
        XCTAssertTrue(try DayRecordSnapshot.routePoints(for: pending.playID, in: reader).isEmpty)

        let url = try snapshot.writeGPX(day: day, in: reader)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let stamp = day.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
        let expected = GPXWriter.gpx(name: "Strolly \(stamp)", tracks: [
            .init(name: "A & B — Artist", route: recordedRoute),
            .init(name: "One point per segment — Artist", route: sparseRoute)
        ])
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), expected)

        first.status = .pending
        singleton.observedAt = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: day))
        try store.save()
        // 一覧を取得した後に状態や日付が変わった曲は、古い一覧のIDから読んでも表示しない。
        XCTAssertTrue(try snapshot.mapRoutes(day: day, in: reader).isEmpty)
        XCTAssertTrue(try snapshot.replayItems(day: day, in: reader).isEmpty)
        XCTAssertThrowsError(try snapshot.writeGPX(day: day, in: reader)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoSuchFile)
        }
    }

    @MainActor
    private struct Fixture {
        let context: ModelContext

        @discardableResult
        func insert(_ title: String, at date: Date) -> TrackPlayRecord {
            let track = TrackInfo(id: "1", title: title, artist: "Artist", durationMs: 60_000)
            let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: date)
            play.status = .processed
            context.insert(play)
            return play
        }
    }
}
