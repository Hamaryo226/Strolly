import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class PlaceMemoryCatalogTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let day: TimeInterval = 24 * 3600

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testRecentPlaySuppressesEarlierPlayAndDeletionInvalidatesCatalog() throws {
        try withStore { container in
            let context = container.mainContext
            let older = try insertPlay("older", at: now - 8 * day, in: context)
            let newer = try insertPlay("newer", at: now - 6 * day, in: context)
            try context.save()

            let sevenDaysAfterNewer = now + day
            let initial = try read(container, version: 1)
            XCTAssertTrue(initial.spots.isEmpty)
            XCTAssertTrue(initial.isCurrent(historyVersion: 1, calendar: calendar, now: sevenDaysAfterNewer))
            XCTAssertFalse(initial.isCurrent(historyVersion: 1, calendar: calendar, now: sevenDaysAfterNewer + 1))
            XCTAssertFalse(initial.isCurrent(historyVersion: 1, calendar: calendar, now: now - 1))
            var changedTimeZone = calendar
            changedTimeZone.timeZone = TimeZone(secondsFromGMT: 9 * 3600)!
            XCTAssertFalse(initial.isCurrent(historyVersion: 1, calendar: changedTimeZone, now: now))
            XCTAssertTrue(try read(container, version: 1, at: sevenDaysAfterNewer).spots.isEmpty)
            XCTAssertEqual(try read(container, version: 1, at: sevenDaysAfterNewer + 1).spots.values.map(\.trackID), ["newer"])

            context.delete(newer)
            try context.save()
            XCTAssertFalse(initial.isCurrent(historyVersion: 2, calendar: calendar, now: now))
            let afterFirstDeletion = try read(container, version: 2)
            XCTAssertEqual(afterFirstDeletion.spots.values.map(\.trackID), ["older"])

            context.delete(older)
            try context.save()
            XCTAssertFalse(afterFirstDeletion.isCurrent(historyVersion: 3, calendar: calendar, now: now))
            XCTAssertTrue(try read(container, version: 3).spots.isEmpty)
        }
    }

    func testYearBoundaryMakesInfrequentlyVisitedLocationEligibleAgain() throws {
        try withStore { container in
            let context = container.mainContext
            let oldest = now - 365 * day + 3600
            for offset in 0..<15 {
                try insertPlay("day\(offset)", at: oldest + Double(offset) * day, in: context)
            }
            try insertPlay("sameDay", at: oldest + 14 * day + 60, in: context)
            try context.save()

            let expiry = now + 3600
            let initial = try read(container, version: 1)
            XCTAssertTrue(initial.spots.isEmpty)
            XCTAssertTrue(initial.isCurrent(historyVersion: 1, calendar: calendar, now: expiry))
            XCTAssertFalse(initial.isCurrent(historyVersion: 1, calendar: calendar, now: expiry + 1))
            XCTAssertTrue(try read(container, version: 1, at: expiry).spots.isEmpty)
            XCTAssertEqual(try read(container, version: 1, at: expiry + 1).spots.values.map(\.trackID), ["sameDay"])

            let forward = try PlaceMemoryCatalog.read(in: container, historyVersion: 1, now: expiry + 1,
                                                       calendar: calendar, previous: initial, changedIDs: [])
            XCTAssertEqual(forward.spots.values.map(\.trackID), ["sameDay"])
            let backward = try PlaceMemoryCatalog.read(in: container, historyVersion: 1, now: now,
                                                        calendar: calendar, previous: forward, changedIDs: [])
            XCTAssertTrue(backward.spots.isEmpty)
        }
    }

    func testChangesUpdateOnlyTheAffectedVisitsAndMatchAFullRead() throws {
        try withStore { container in
            let context = container.mainContext
            let older = try insertPlay("older", at: now - 12 * day, in: context)
            let moved = try insertPlay("moved", at: now - 9 * day, in: context)
            let removed = try insertPlay("removed", at: now - 8 * day, latitude: 36, in: context)
            try context.save()
            let initial = try read(container, version: 1)

            let corrected = try route(at: moved.observedAt, latitude: 36)
            moved.storeRoute(try JSONEncoder().encode(corrected), decoded: corrected)
            moved.title = "Corrected song"
            let removedID = removed.playID
            context.delete(removed)
            let added = try insertPlay("added", at: now - 8 * day, latitude: 37, in: context)
            let changes = Set([moved.playID, removedID, added.playID])
            try context.save()
            let incremental = try PlaceMemoryCatalog.read(in: container, historyVersion: 2, now: now,
                                                            calendar: calendar, previous: initial, changedIDs: changes)
            let full = try read(container, version: 2)
            XCTAssertEqual(incremental.spots.mapValues(\.trackID), full.spots.mapValues(\.trackID))
            XCTAssertEqual(incremental.spots.mapValues(\.center), full.spots.mapValues(\.center))
            XCTAssertEqual(incremental.spots.mapValues(\.title), full.spots.mapValues(\.title))
            let result = Dictionary(uniqueKeysWithValues: incremental.spots.values.map { ($0.trackID, $0.center.latitude) })
            XCTAssertEqual(result, [older.trackID: 35, moved.trackID: 36, added.trackID: 37])
        }
    }

    func testPlaceCatalogChecksTheRouteContentBeforeReusingASpotlightPoint() throws {
        try withStore { container in
            let context = container.mainContext
            let play = try insertPlay("original", at: now - 9 * day, in: context)
            play.processedAt = play.observedAt + 30
            try context.save()

            var points = SpotlightRoutePoints()
            _ = points.point(for: play.playID, data: play.routeData, revision: play.processedAt)
            points.save(in: container)
            XCTAssertEqual(try read(container, version: 1).spots.values.first?.center.latitude, 35)

            let corrected = try route(at: play.observedAt, latitude: 36)
            play.storeRoute(try JSONEncoder().encode(corrected), decoded: corrected)
            try context.save()
            XCTAssertEqual(try read(container, version: 2).spots.values.first?.center.latitude, 36)
            XCTAssertEqual(SpotlightRoutePoints.load(in: container).matching(play.playID, revision: play.processedAt)?.point?.latitude, 35)
        }
    }

    func testTimeZoneChangeRecountsDaysUsingExistingVisits() throws {
        try withStore { container in
            let context = container.mainContext
            let start = calendar.startOfDay(for: now - 30 * day)
            for index in 0..<14 {
                try insertPlay("day\(index)", at: start + Double(index) * day + 1800, in: context)
            }
            try insertPlay("evening", at: start + 13 * day + 18 * 3600, in: context)
            try context.save()
            let utc = try read(container, version: 1)
            XCTAssertEqual(utc.spots.values.map(\.trackID), ["evening"])

            var western = calendar
            western.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: -9 * 3600))
            let updated = try PlaceMemoryCatalog.read(in: container, historyVersion: 1, now: now,
                                                       calendar: western, previous: utc, changedIDs: [])
            XCTAssertTrue(updated.spots.isEmpty)
        }
    }

    func testBackfilledVisitWithTheSameStartTimeUsesTheSameSongAsAFullRead() throws {
        try withStore { container in
            let context = container.mainContext
            let start = now - 9 * day
            let existing = try insertPlay("existing", at: start + 15, in: context)
            existing.startedAt = start
            try context.save()
            let initial = try read(container, version: 1)

            let backfilled = try insertPlay("backfilled", at: start + 5, in: context)
            backfilled.startedAt = start
            try context.save()
            let updated = try PlaceMemoryCatalog.read(in: container, historyVersion: 2, now: now, calendar: calendar,
                                                       previous: initial, changedIDs: [backfilled.playID])
            XCTAssertEqual(updated.spots.values.map(\.trackID), ["backfilled"])
            XCTAssertEqual(updated.spots.mapValues(\.trackID), try read(container, version: 2).spots.mapValues(\.trackID))
        }
    }

    private func read(_ container: ModelContainer, version: Int, at date: Date? = nil) throws -> PlaceMemoryCatalog {
        try PlaceMemoryCatalog.read(in: container, historyVersion: version, now: date ?? now, calendar: calendar)
    }

    private func withStore(_ body: (ModelContainer) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let configuration = ModelConfiguration(schema: schema, url: folder.appendingPathComponent("history.store"))
        try body(ModelContainer(for: schema, configurations: configuration))
    }

    @discardableResult
    private func insertPlay(_ id: String, at date: Date, latitude: Double = 35, in context: ModelContext) throws -> TrackPlayRecord {
        let route = try route(at: date, latitude: latitude)
        let track = TrackInfo(id: id, title: id, artist: "Artist", durationMs: 20_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: date)
        play.storeRoute(try JSONEncoder().encode(route), decoded: route)
        play.status = .processed
        context.insert(play)
        return play
    }

    private func route(at date: Date, latitude: Double) throws -> PlayRoute {
        let end = date + 20
        let run = PlayRun(songStartMs: 0, songEndMs: 20_000, wallStart: date, wallEnd: end)
        return try RouteSlicer().slice(runs: [run], locations: [
            TimedCoordinate(timestamp: date, coordinate: GeoPoint(latitude: latitude, longitude: 139)),
            TimedCoordinate(timestamp: end, coordinate: GeoPoint(latitude: latitude, longitude: 139.001)),
        ])
    }
}
