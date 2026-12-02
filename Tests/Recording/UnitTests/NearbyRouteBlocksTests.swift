import MapKit
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class NearbyRouteBlocksTests: XCTestCase {
    func testDistantBlocksAreSkippedAndUnindexedRoutesAreCheckedInOrder() throws {
        let target = GeoPoint(latitude: 35.68, longitude: 139.76)
        let cities = [target, GeoPoint(latitude: 34.70, longitude: 135.50),
                      GeoPoint(latitude: 35.18, longitude: 136.90), GeoPoint(latitude: 43.06, longitude: 141.35)]
        let plays = (0..<5_000).map { index in
            let point = index == 100 || index == 101 ? target : cities[1 + (index / 1_600) % 3]
            let play = makePlay(index, bounds: bounds(at: point))
            if index == 4_999 { play.routeBoundsSource = nil }
            return MapPlayRecord(play)
        }
        let area = query(around: target)
        let history = try MapHistorySnapshot(plays: plays)
        var fallbackCalls = 0
        let candidates = try history.nearbyCandidates(in: area) {
            fallbackCalls += 1
            return $0.indexedBounds
        }
        let linear = plays.filter { area.mayIntersect($0.indexedBounds) }
        XCTAssertEqual(candidates, linear)
        XCTAssertEqual(candidates.map(\.playID), [plays[100].playID, plays[101].playID, plays[4_999].playID])
        XCTAssertEqual(fallbackCalls, 1)
        let blocks = try XCTUnwrap(NearbyRouteBlocks(plays))
        let ranges = try XCTUnwrap(blocks.matchingRanges(in: area, playCount: plays.count))
        XCTAssertEqual(ranges.reduce(0) { $0 + $1.count }, 40)
    }

    func testMatchesLinearSearchAcrossDateLineHighLatitudesAndMissingBounds() throws {
        let points = [GeoPoint(latitude: 42, longitude: -179.9999), GeoPoint(latitude: 42, longitude: 179.9999),
                      GeoPoint(latitude: 86, longitude: 11), GeoPoint(latitude: 37, longitude: 140),
                      GeoPoint(latitude: 42, longitude: 181)]
        let plays = (0..<288).map { index in
            let point = points[index / 32 % points.count]
            let play = makePlay(index, bounds: index == 286 ? nil : bounds(at: point))
            if index == 287 { play.routeBoundsSource = nil }
            return MapPlayRecord(play)
        }
        let history = try MapHistorySnapshot(plays: plays)
        for point in points.prefix(4) {
            let area = query(around: point)
            let indexed = try history.nearbyCandidates(in: area, boundsForUnindexed: \.indexedBounds)
            XCTAssertEqual(indexed, plays.filter { area.mayIntersect($0.indexedBounds) })
        }
    }

    func testUsesSequentialScanWhenMostRoutesAreNearby() throws {
        let point = GeoPoint(latitude: 35.68, longitude: 139.76)
        let area = query(around: point)
        let plays = (0..<512).map { MapPlayRecord(makePlay($0, bounds: bounds(at: point))) }
        let blocks = try XCTUnwrap(NearbyRouteBlocks(plays))
        XCTAssertNil(try blocks.matchingRanges(in: area, playCount: plays.count))
        let history = try MapHistorySnapshot(plays: plays)
        XCTAssertEqual(try history.nearbyCandidates(in: area, boundsForUnindexed: \.indexedBounds), plays)
    }

    func testCorrectionMovesARecordIntoAnAlreadyLoadedSearchArea() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let far = GeoPoint(latitude: 34.70, longitude: 135.50)
        let near = GeoPoint(latitude: 35.68, longitude: 139.76)
        let area = query(around: near)
        let records = (0..<256).map { makePlay($0, bounds: bounds(at: far)) }
        records.forEach(context.insert)
        try context.save()

        let initial = try MapHistoryUpdate.read(in: container, calendar: .current, previous: nil, previousDayCounts: [], changedIDs: nil)
        let old = try XCTUnwrap(initial.history)
        XCTAssertTrue(try old.nearbyCandidates(in: area, boundsForUnindexed: \.indexedBounds).isEmpty)
        records[100].roadMatchedAt = date + 500
        records[100].storeRouteBounds(bounds(at: near))
        try context.save()

        let update = try MapHistoryUpdate.read(in: container, calendar: .current, previous: old,
                                               previousDayCounts: initial.dayCounts ?? [], changedIDs: [records[100].playID])
        let new = try XCTUnwrap(update.history)
        XCTAssertEqual(try new.nearbyCandidates(in: area, boundsForUnindexed: \.indexedBounds).map(\.playID), [records[100].playID])
    }

    func testStoreLookupMatchesHistoryAcrossDateLineHighLatitudesAndStaleBounds() throws {
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
        let context = container.mainContext
        let tokyo = GeoPoint(latitude: 35.68, longitude: 139.76)
        let osaka = GeoPoint(latitude: 34.70, longitude: 135.50)
        let west = GeoPoint(latitude: 42, longitude: -179.9999)
        let east = GeoPoint(latitude: 42, longitude: 179.9999)
        let high = GeoPoint(latitude: 86, longitude: 11)
        let outsideWorld = GeoPoint(latitude: 42, longitude: 181)
        let points = [tokyo, osaka, west, east, high, outsideWorld]
        let records = points.enumerated().map { makePlay($0.offset, bounds: bounds(at: $0.element)) }
        let stale = makePlay(10, bounds: bounds(at: osaka))
        stale.roadMatchedAt = date + 500
        let missing = makePlay(11, bounds: nil)
        missing.routeBoundsSource = nil
        let partial = makePlay(12, bounds: bounds(at: osaka))
        partial.routeEast = nil
        let noRoute = makePlay(13, bounds: nil)
        let pending = makePlay(14, bounds: bounds(at: tokyo))
        pending.status = .pending
        (records + [stale, missing, partial, noRoute, pending]).forEach(context.insert)
        try context.save()
        let history = try XCTUnwrap(MapHistoryUpdate.read(in: container, calendar: .current,
                                                           previous: nil, previousDayCounts: [], changedIDs: nil).history)
        let missingID = missing.playID
        func cachedBounds(_ play: MapPlayRecord) -> MapPlayRecord.RouteBounds? {
            play.playID == missingID ? .area(southWest: tokyo, northEast: tokyo) : nil
        }
        for point in points {
            let area = query(around: point)
            let stored = try MapHistoryUpdate.nearbyCandidates(in: area, container: container, boundsForUnindexed: cachedBounds)
            let indexed = try history.nearbyCandidates(in: area, boundsForUnindexed: cachedBounds)
            XCTAssertEqual(stored, indexed, "\(point)")
        }
        let area = query(around: tokyo)
        let result = try MapHistoryUpdate.nearbyCandidates(in: area, container: container, boundsForUnindexed: cachedBounds)
        XCTAssertTrue(result.contains { $0.playID == stale.playID })
        XCTAssertTrue(result.contains { $0.playID == partial.playID })
        XCTAssertFalse(result.contains { $0.playID == noRoute.playID })
    }

    private let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func makePlay(_ index: Int, bounds: (southWest: GeoPoint, northEast: GeoPoint)?) -> TrackPlayRecord {
        let track = TrackInfo(id: "example", title: "Example", artist: "Artist", durationMs: 180_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: date + Double(index))
        play.status = .processed
        play.storeRouteBounds(bounds)
        return play
    }

    private func bounds(at point: GeoPoint) -> (southWest: GeoPoint, northEast: GeoPoint) { (point, point) }

    private func query(around point: GeoPoint) -> NearbyRouteArea {
        let center = MKMapPoint(CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude))
        let radius = 100.0
        let limit = radius * MKMapPointsPerMeterAtLatitude(point.latitude)
        let rect = MKMapRect(x: center.x - limit, y: center.y - limit, width: limit * 2, height: limit * 2)
        return NearbyRouteArea(point: point, radius: radius, rect: rect)
    }
}
