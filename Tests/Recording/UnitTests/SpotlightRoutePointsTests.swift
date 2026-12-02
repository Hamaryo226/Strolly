import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class SpotlightRoutePointsTests: XCTestCase {
    func testLegacyCacheIsUpgradedAndReloadedWithTheRouteRevision() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let db = folder.appendingPathComponent("history.store")
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, url: db))
        let id = UUID()
        let revision = Date()
        let data = try route(latitude: 35)
        var old = SpotlightRoutePoints()
        let first = old.point(for: id, data: data, revision: nil)
        XCTAssertEqual(first?.latitude, 35)
        old.save(in: container)

        var upgraded = SpotlightRoutePoints.load(in: container)
        XCTAssertNil(upgraded.matching(id, revision: revision))
        XCTAssertEqual(upgraded.point(for: id, data: data, revision: revision), first)
        upgraded.save(in: container)
        let reopened = SpotlightRoutePoints.load(in: container)
        XCTAssertEqual(reopened.matching(id, revision: revision)?.point, first)
        XCTAssertNil(reopened.matching(id, revision: revision.addingTimeInterval(1)))
    }

    func testRevalidationUsesChangedBytesEvenWithTheSameRevision() throws {
        var cache = SpotlightRoutePoints()
        let id = UUID()
        let revision = Date()
        XCTAssertEqual(cache.point(for: id, data: try route(latitude: 35), revision: revision)?.latitude, 35)
        XCTAssertEqual(cache.point(for: id, data: try route(latitude: 36), revision: revision)?.latitude, 36)
        XCTAssertEqual(cache.matching(id, revision: revision)?.point?.latitude, 36)

        let noRoute = revision.addingTimeInterval(1)
        XCTAssertNil(cache.point(for: id, data: nil, revision: noRoute))
        XCTAssertNotNil(cache.matching(id, revision: noRoute))
        XCTAssertNil(cache.matching(id, revision: noRoute)?.point)
        cache.retain([:])
        XCTAssertNil(cache.matching(id, revision: noRoute))
    }

    func testLoadedSnapshotObservesAtomicReplacementAndDeletion() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let db = folder.appendingPathComponent("history.store")
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, url: db))
        let file = db.appendingPathExtension("spotlight-route-points-v1.json")
        let id = UUID()
        let revision = Date()
        let modification = Date(timeIntervalSince1970: 1_700_000_000)

        var original = SpotlightRoutePoints()
        _ = original.point(for: id, data: try route(latitude: 35), revision: revision)
        original.save(in: container)
        try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: file.path)
        let initial = SpotlightRoutePoints.load(in: container)
        XCTAssertEqual(initial.matching(id, revision: revision)?.point?.latitude, 35)
        XCTAssertEqual(SpotlightRoutePoints.load(in: container), initial)

        var replacement = SpotlightRoutePoints()
        _ = replacement.point(for: id, data: try route(latitude: 36), revision: revision)
        replacement.save(in: container)
        try FileManager.default.setAttributes([.modificationDate: modification], ofItemAtPath: file.path)
        XCTAssertEqual(SpotlightRoutePoints.load(in: container).matching(id, revision: revision)?.point?.latitude, 36)
        XCTAssertEqual(initial.matching(id, revision: revision)?.point?.latitude, 35)

        try FileManager.default.removeItem(at: file)
        XCTAssertNil(SpotlightRoutePoints.load(in: container).matching(id, revision: revision))
    }

    func testSearchReadsTheCurrentRouteWithoutChangingTheIndexSnapshot() throws {
        let id = UUID()
        let revision = Date()
        var snapshot = SpotlightRoutePoints()
        _ = snapshot.point(for: id, data: try route(latitude: 35), revision: revision)
        let original = snapshot
        XCTAssertEqual(snapshot.resolvedPoint(for: id, data: try route(latitude: 36))?.latitude, 36)
        XCTAssertEqual(snapshot, original)
        XCTAssertEqual(snapshot.matching(id, revision: revision)?.point?.latitude, 35)
    }

    private func route(latitude: Double) throws -> Data {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let end = start.addingTimeInterval(20)
        let run = PlayRun(songStartMs: 0, songEndMs: 20_000, wallStart: start, wallEnd: end)
        let route = try RouteSlicer().slice(runs: [run], locations: [
            TimedCoordinate(timestamp: start, coordinate: GeoPoint(latitude: latitude, longitude: 139)),
            TimedCoordinate(timestamp: end, coordinate: GeoPoint(latitude: latitude, longitude: 139.001)),
        ])
        return try JSONEncoder().encode(route)
    }
}
