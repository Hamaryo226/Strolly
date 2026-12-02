import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class MapRouteCacheTests: XCTestCase {
    func testDetailFactsKeepTheOneMeterSeekThreshold() throws {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let run = PlayRun(songStartMs: 0, songEndMs: 10_000, wallStart: start, wallEnd: start + 10)
        for (longitudeOffset, hasMovement) in [(0.0, false), (0.000005, false), (0.00002, true)] {
            let locations = [TimedCoordinate(timestamp: start, coordinate: .init(latitude: 35, longitude: 139)),
                             TimedCoordinate(timestamp: start + 10,
                                             coordinate: .init(latitude: 35, longitude: 139 + longitudeOffset))]
            let route = try RouteSlicer().slice(runs: [run], locations: locations)
            let detail = PlayDetailFacts(route: route)
            XCTAssertEqual(detail.distanceMeters, route.distanceMeters)
            XCTAssertEqual(detail.hasMovement, hasMovement)
        }
    }

    func testOverlappingScansPreserveDrawingOrderAndCameraBounds() async throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let track = TrackInfo(id: "route", title: "Song", artist: "Artist", durationMs: 10_000)
        let run = PlayRun(songStartMs: 0, songEndMs: 10_000, wallStart: start, wallEnd: start + 10)
        let records = try (0..<144).map { index in
            let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: start + Double(index))
            play.status = .processed
            if index != 63 {
                let west = 139 + Double(index) * 0.001
                let locations = [TimedCoordinate(timestamp: start, coordinate: .init(latitude: 35, longitude: west)),
                                 TimedCoordinate(timestamp: start + 10, coordinate: .init(latitude: 35, longitude: west + 0.0001))]
                play.routeData = try JSONEncoder().encode(RouteSlicer().slice(runs: [run], locations: locations))
            }
            context.insert(play)
            return play
        }
        try context.save()
        let snapshot = records.map(MapPlayRecord.init)
        // 描画とカメラが一覧を読み終えたあとで更新された経路は、古い版の描画に混ぜない。
        records[129].roadMatchedAt = start + 200
        try context.save()

        let cache = MapRouteCache()
        let cameraRecords = Array(snapshot.dropFirst(2).reversed())
        let draw = Task.detached {
            var ids: [UUID] = []
            try cache.forEach(snapshot, in: container) { _, record, _ in ids.append(record.playID) }
            return ids
        }
        let fit = Task.detached {
            try cache.cameraBounds(for: cameraRecords, in: container).map(\.southWest.longitude)
        }
        let validIndices = snapshot.indices.filter { $0 != 63 && $0 != 129 }
        let drawn = try await draw.value
        let westEdges = try await fit.value
        XCTAssertEqual(drawn, validIndices.map { snapshot[$0].playID })
        XCTAssertEqual(westEdges, validIndices.dropFirst(2).reversed().map { 139 + Double($0) * 0.001 })
        XCTAssertEqual(cache.indexedBounds(for: snapshot[63]), .noRoute)
        XCTAssertNil(cache.indexedBounds(for: snapshot[129]))
    }
}
