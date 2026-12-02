import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class PlayHistoryPageTests: XCTestCase {
    func testOnlyChangedRowIsReplacedInAnEightHundredRowPage() throws {
        let container = try makeContainer()
        let context = container.mainContext
        var changed: TrackPlayRecord?
        for index in 0..<900 {
            let play = insert(at: date + Double(index), into: context)
            if index == 500 { changed = play }
        }
        try context.save()
        let page = try PlayHistoryPage.load(after: nil, limit: 800, in: ModelContext(container))
        let play = try XCTUnwrap(changed)
        play.status = .discarded
        play.discardReason = .skipped
        try context.save()

        let updated = try XCTUnwrap(page.updating([play.playID], in: ModelContext(container)))
        XCTAssertEqual(updated.entries.map(\.id), page.entries.map(\.id))
        XCTAssertEqual(updated.entries.filter { $0.status == .discarded }.map(\.id), [play.playID])
        XCTAssertEqual(updated.entries.first { $0.id == play.playID }?.discardReason, .skipped)
        XCTAssertEqual(updated.next, page.next)
    }

    func testNewRowsRespectSameTimeOrderingAndKeepTheUnreadBoundary() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let newest = insert(at: date + 1, into: context)
        let boundary = insert(at: date, id: id("5"), into: context)
        let older = insert(at: date - 1, into: context)
        try context.save()
        let page = try PlayHistoryPage.load(after: nil, limit: 2, in: ModelContext(container))

        let higherID = insert(at: date, id: id("7"), into: context)
        let lowerID = insert(at: date, id: id("3"), into: context)
        let added = insert(at: date + 2, into: context)
        newest.status = .processed
        try context.save()
        let updated = try XCTUnwrap(page.updating([higherID.playID, lowerID.playID, added.playID, newest.playID], in: ModelContext(container)))

        XCTAssertEqual(updated.entries.map(\.id), [added.playID, newest.playID, higherID.playID, boundary.playID])
        XCTAssertEqual(updated.entries[1].status, .processed)
        XCTAssertEqual(updated.next, page.next)
        let rest = try PlayHistoryPage.load(after: updated.next, limit: 10, in: ModelContext(container))
        XCTAssertEqual(rest.entries.map(\.id), [lowerID.playID, older.playID])
    }

    func testUnknownOrMovedRecordRequiresReload() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let play = insert(at: date, into: context)
        try context.save()
        let page = try PlayHistoryPage.load(after: nil, limit: 10, in: ModelContext(container))
        XCTAssertNil(try page.updating([UUID()], in: ModelContext(container)))

        play.observedAt = date - 1
        try context.save()
        XCTAssertNil(try page.updating([play.playID], in: ModelContext(container)))
    }

    func testRecordUpdateWaitsForOlderPageAndPatchesItsRows() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let plays = (0..<415).map { insert(at: date + Double($0), into: context) }
        try context.save()
        let records = RecordChanges()
        let reader = PausedHistoryReader()
        let history = PlayHistoryLoader(records: records, read: reader.read)
        await history.refresh(history.revision, in: container)
        let cursor = try XCTUnwrap(history.page?.next)

        let next = Task { await history.loadNext(after: cursor, in: container) }
        await reader.waitForNextPage()
        let inserted = insert(at: date + 25.5, into: context)
        plays[40].status = .processed
        try records.savePlaybackChanges(in: context)
        let revision = try await waitForHistoryUpdate(records, in: history)
        let refresh = Task { await history.refresh(revision, in: container) }
        await Task.yield()
        XCTAssertEqual(reader.requests.count, 2)

        reader.resumeNextPage()
        await next.value
        await refresh.value
        XCTAssertEqual(reader.requests.map(\.cursor), [nil, cursor, nil])
        XCTAssertEqual(reader.requests.last?.previous?.entries.count, 400)
        XCTAssertEqual(reader.requests.last?.changes, [inserted.playID, plays[40].playID])
        let expected = try PlayHistoryPage.load(after: nil, limit: 401, in: ModelContext(container))
        XCTAssertEqual(history.page?.entries, expected.entries)
        XCTAssertEqual(history.page?.next, expected.next)

        let lastCursor = try XCTUnwrap(history.page?.next)
        await history.loadNext(after: lastCursor, in: container)
        XCTAssertEqual(history.page?.entries.count, 416)
        XCTAssertNil(history.page?.next)
    }

    func testDeletionDiscardsAnOlderPageReadBeforeIt() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let plays = (0..<205).map { insert(at: date + Double($0), into: context) }
        try context.save()
        let records = RecordChanges()
        let reader = PausedHistoryReader()
        let history = PlayHistoryLoader(records: records, read: reader.read)
        await history.refresh(history.revision, in: container)
        let cursor = try XCTUnwrap(history.page?.next)

        let next = Task { await history.loadNext(after: cursor, in: container) }
        await reader.waitForNextPage()
        let removed = plays[2].playID
        context.delete(plays[2])
        try context.save()
        records.changed(deleted: true, widgetPlayIDs: [removed], mapPlayIDs: [removed])
        XCTAssertNil(history.page)

        let refresh = Task { await history.refresh(history.revision, in: container) }
        reader.resumeNextPage()
        await next.value
        await refresh.value
        let newCursor = try XCTUnwrap(history.page?.next)
        await history.loadNext(after: newCursor, in: container)
        let expected = try PlayHistoryPage.load(after: nil, limit: 205, in: ModelContext(container))
        XCTAssertEqual(history.page?.entries, expected.entries)
        XCTAssertEqual(history.page?.entries.count, 204)
        XCTAssertNil(history.page?.next)
    }

    func testGPSRestorationPublishesOnlyChangedDistancesToPlayHistory() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let changed = insert(at: date + 3, into: context)
        let sameDistance = insert(at: date + 2, into: context)
        let railFlag = insert(at: date + 1, into: context)
        let shortRoute = try route(latitudeDelta: 0.001)
        let longRoute = try route(latitudeDelta: 0.002)
        for play in [changed, sameDistance, railFlag] { play.status = .processed }
        changed.route = shortRoute
        changed.rawRoute = longRoute
        changed.roadMatch = .matched
        sameDistance.route = shortRoute
        sameDistance.rawRoute = shortRoute
        sameDistance.roadMatch = .matched
        railFlag.railChecked = true
        try context.save()
        let original = try PlayHistoryPage.load(after: nil, limit: 200, in: ModelContext(container))

        let result = try RouteMaintenance([.restoreGPS, .recheckRails]).apply(in: container)
        XCTAssertEqual(result.mapPlayIDs, [changed.playID, sameDistance.playID])
        XCTAssertEqual(result.distancePlayIDs, [changed.playID])
        let records = RecordChanges()
        result.publish(to: records)
        let deadline = ContinuousClock.now + .seconds(3)
        while (records.version == 0 || records.playHistoryVersion == 0), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(records.playIDsChanged(after: 0), [changed.playID, sameDistance.playID])
        XCTAssertEqual(records.summaryVersion, 1)
        XCTAssertEqual(records.summaryPlayIDsChanged(after: 0), [changed.playID])
        let changedIDs = try XCTUnwrap(records.playHistoryIDsChanged(after: 0))
        XCTAssertEqual(changedIDs, [changed.playID])
        let reader = ModelContext(container)
        let refreshed = try XCTUnwrap(original.updating(changedIDs, in: reader))
        XCTAssertEqual(refreshed.entries, try PlayHistoryPage.load(after: nil, limit: 200, in: reader).entries)
        let persisted = try reader.fetch(FetchDescriptor<TrackPlayRecord>())
        XCTAssertFalse(try XCTUnwrap(persisted.first { $0.playID == railFlag.playID }).railChecked)
    }

    func testManyRailFlagChangesDoNotRefreshPlayHistoryOrSummaries() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        for index in 0...RecordChanges.mapPlayLimit {
            let play = insert(at: date + Double(index), into: context)
            play.status = .processed
            play.railStretchCount = 1
        }
        try context.save()

        let result = try RouteMaintenance.removeRailMatches.apply(in: container)
        XCTAssertNil(result.mapPlayIDs)
        XCTAssertEqual(result.distancePlayIDs, [])
        let records = RecordChanges()
        result.publish(to: records)
        let deadline = ContinuousClock.now + .seconds(3)
        while records.version == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(records.version, 1)
        XCTAssertEqual(records.summaryVersion, 0)
        XCTAssertEqual(records.playHistoryVersion, 0)
        XCTAssertNil(records.playIDsChanged(after: 0))
        XCTAssertEqual(records.summaryPlayIDsChanged(after: 0), [])
    }

    func testRouteMaintenanceCombinesRulesOnDisk() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        let configuration = ModelConfiguration(schema: schema, url: folder.appending(path: "Records.store"))
        let container = try ModelContainer(for: schema, configurations: configuration)
        let context = container.mainContext
        let recent = Date()
        let earlier = recent.addingTimeInterval(-30 * 24 * 3600)
        let restored = insert(at: recent, into: context)
        let rail = insert(at: earlier, into: context)
        let rematched = insert(at: recent, into: context)
        let old = insert(at: earlier, into: context)
        let pending = insert(at: recent, into: context)
        let correctedRoute = try route(latitudeDelta: 0.001)
        for play in [restored, rail, rematched, old, pending] {
            play.status = .processed
            play.route = correctedRoute
            play.roadMatch = .matched
        }
        restored.rawRoute = try route(latitudeDelta: 0.003)
        restored.railStretchCount = 1
        rail.railStretchCount = 1
        pending.status = .pending
        pending.railStretchCount = 1
        try context.save()
        let originalRouteData = try XCTUnwrap(restored.rawRouteData)

        let maintenance: RouteMaintenance = [.restoreGPS, .removeRailMatches, .rematchRecentRoutes]
        let result = try maintenance.apply(in: container)
        XCTAssertEqual(result.mapPlayIDs, [restored.playID, rail.playID, rematched.playID])
        XCTAssertEqual(result.distancePlayIDs, [restored.playID])
        let reader = ModelContext(container)
        let saved = try reader.fetch(FetchDescriptor<TrackPlayRecord>())
        let byPlayID = Dictionary(uniqueKeysWithValues: saved.map { ($0.playID, $0) })
        XCTAssertEqual(try XCTUnwrap(byPlayID[restored.playID]).routeData, originalRouteData)
        XCTAssertNil(try XCTUnwrap(byPlayID[restored.playID]).rawRouteData)
        XCTAssertEqual(try XCTUnwrap(byPlayID[rail.playID]).railStretchCount, 0)
        XCTAssertNil(try XCTUnwrap(byPlayID[rematched.playID]).roadMatch)
        XCTAssertEqual(try XCTUnwrap(byPlayID[old.playID]).roadMatch, .matched)
        XCTAssertEqual(try XCTUnwrap(byPlayID[pending.playID]).railStretchCount, 1)

        let repeated = try maintenance.apply(in: container)
        XCTAssertEqual(repeated.mapPlayIDs, [])
        XCTAssertEqual(repeated.distancePlayIDs, [])
    }

    func testSavingStartAndDiscardOnlyPublishesHistoryAndCountChanges() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let changes = RecordChanges()
        let play = insert(at: date, into: context)
        try changes.savePlaybackChanges(in: context)
        play.status = .discarded
        play.discardReason = .skipped
        try changes.savePlaybackChanges(in: context)
        let deadline = ContinuousClock.now + .seconds(3)
        while changes.playHistoryVersion == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(changes.playHistoryVersion, 1)
        XCTAssertEqual(changes.playHistoryIDsChanged(after: 0), [play.playID])
        XCTAssertEqual(changes.playCountVersion, 1)
        XCTAssertEqual(changes.version, 0)
        XCTAssertEqual(changes.summaryVersion, 0)
    }

    private let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func waitForHistoryUpdate(_ records: RecordChanges, in history: PlayHistoryLoader) async throws -> PlayHistoryLoader.Revision {
        let deadline = ContinuousClock.now + .seconds(3)
        while records.playHistoryVersion == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(records.playHistoryVersion, 1)
        return history.revision
    }

    @MainActor
    private final class PausedHistoryReader {
        private(set) var requests: [PlayHistoryLoader.ReadRequest] = []
        private var paused: CheckedContinuation<Void, Never>?
        private var started: CheckedContinuation<Void, Never>?
        private var pausesNext = true

        func read(_ request: PlayHistoryLoader.ReadRequest, _ container: ModelContainer) async -> PlayHistoryPage? {
            requests.append(request)
            let page = try? request.fetch(in: container)
            if request.cursor != nil, pausesNext {
                pausesNext = false
                await withCheckedContinuation { continuation in
                    paused = continuation
                    started?.resume()
                    started = nil
                }
            }
            return page
        }

        func waitForNextPage() async {
            if pausesNext { await withCheckedContinuation { started = $0 } }
        }

        func resumeNextPage() {
            paused?.resume()
            paused = nil
        }
    }

    private func route(latitudeDelta: Double) throws -> PlayRoute {
        let end = date + 20
        return try RouteSlicer().slice(runs: [PlayRun(songStartMs: 0, songEndMs: 20_000, wallStart: date, wallEnd: end)],
                                       locations: [TimedCoordinate(timestamp: date, coordinate: .init(latitude: 35, longitude: 139)),
                                                   TimedCoordinate(timestamp: end, coordinate: .init(latitude: 35 + latitudeDelta, longitude: 139))])
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: .init(schema: schema, isStoredInMemoryOnly: true))
    }

    private func insert(at date: Date, id: UUID = UUID(), into context: ModelContext) -> TrackPlayRecord {
        let track = TrackInfo(id: "example", title: "Example", artist: "Artist", durationMs: 180_000)
        let play = TrackPlayRecord(playID: id, track: track, observedAt: date)
        context.insert(play)
        return play
    }

    private func id(_ suffix: String) -> UUID {
        UUID(uuidString: "00000000-0000-0000-0000-00000000000\(suffix)")!
    }
}

/// 記録の通知を検証するテストでは WidgetKit に接続しない。
enum WidgetBridge {
    static func refreshCounts(changing ids: Set<UUID>?) {}
}
