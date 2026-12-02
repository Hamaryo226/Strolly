import SwiftData
import XCTest

@MainActor
final class RecordBackupRestoreTests: XCTestCase {
    func testRestoresPlaybackOnlySessionReferenceAndKeepsFirstDuplicate() async throws {
        let container = try makeStore()
        let session = RecordingSession(startedAt: .distantPast)
        container.mainContext.insert(session)
        try container.mainContext.save()

        let playID = UUID()
        let first = play(playID, session: session.id, title: "最初の曲")
        let duplicate = play(playID, session: session.id, title: "重複")
        let file = try writeBackup(sessions: [], plays: [first, duplicate])
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await RecordBackup.restore(from: file, container: container)

        let records = try ModelContext(container).fetch(FetchDescriptor<TrackPlayRecord>())
        XCTAssertEqual(result.plays, 1)
        XCTAssertEqual(result.skippedPlays, 1)
        XCTAssertEqual(result.sessions, 0)
        XCTAssertEqual(result.restoredPlayIDs, [playID])
        XCTAssertEqual(records.first?.owningSessionID, session.id)
        XCTAssertEqual(records.first?.title, "最初の曲")
        XCTAssertEqual(records.first?.routeData, Data([1, 2, 3]))
    }

    func testMalformedRowAfterSuccessfulBatchLeavesStoreUnchanged() async throws {
        let container = try makeStore()
        let sessionID = UUID()
        var rows = (0..<129).map { _ in play(UUID(), session: sessionID, title: "曲") }
        rows[128]["routeData"] = "not base64!"
        let file = try writeBackup(sessions: [["id": sessionID.uuidString, "startedAt": 0]], plays: rows,
                                   locations: [location(sessionID, at: 1, latitude: 35)],
                                   snapshots: [snapshot(sessionID, at: 1, contentID: "42")])
        defer { try? FileManager.default.removeItem(at: file) }

        do {
            _ = try await RecordBackup.restore(from: file, container: container)
            XCTFail("Expected to reject the malformed backup")
        } catch RecordBackup.BackupError.unreadable {
            let context = ModelContext(container)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<RecordingSession>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocationSample>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<PlaybackSnapshotRecord>()), 0)
            XCTAssertEqual(try context.fetchCount(FetchDescriptor<TrackPlayRecord>()), 0)
        }
    }

    func testRestoreKeepsChangedPlayIDsUpToTheIncrementalRefreshLimit() async throws {
        let container = try makeStore()
        let session = UUID()
        let limit = RecordChanges.mapPlayLimit
        let knownID = UUID()
        let ids = (0..<limit).map { _ in UUID() }

        func restore(_ playIDs: [UUID]) async throws -> RecordBackup.Summary {
            let file = try writeBackup(sessions: [], plays: playIDs.map { play($0, session: session, title: "曲") })
            defer { try? FileManager.default.removeItem(at: file) }
            return try await RecordBackup.restore(from: file, container: container)
        }

        _ = try await restore([knownID])
        let incremental = try await restore(ids + [knownID, ids[0]])
        XCTAssertEqual(incremental.plays, limit)
        XCTAssertEqual(incremental.skippedPlays, 2)
        XCTAssertEqual(incremental.restoredPlayIDs, Set(ids))
        let repeated = try await restore(ids)
        XCTAssertEqual(repeated.restoredPlayIDs, [])
        let fullRefresh = try await restore((0...limit).map { _ in UUID() })
        XCTAssertEqual(fullRefresh.plays, limit + 1)
        XCTAssertNil(fullRefresh.restoredPlayIDs)
    }

    func testSparseDatesKeepExistingLocationsAndLegacySnapshots() async throws {
        let container = try makeStore()
        let context = container.mainContext
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
        let end = base.addingTimeInterval(604_800.5)
        let newTime = base.addingTimeInterval(12.25)
        let session = RecordingSession(startedAt: base)
        context.insert(session)
        context.insert(LocationSample(sessionID: session.id, timestamp: base, latitude: 35.5, longitude: 139,
                                      horizontalAccuracy: 3, speed: 0))
        let legacy = PlaybackSnapshotRecord(observedAt: end, contentKind: "track", contentID: "existing",
                                            progressMs: 1000, isPlaying: true)
        legacy.session = session
        context.insert(legacy)
        try context.save()

        let locations = [base, newTime, end].map { date -> [String: Any] in
            ["sessionID": session.id.uuidString, "timestamp": date.timeIntervalSinceReferenceDate,
             "latitude": 10, "longitude": 139, "horizontalAccuracy": 3, "speed": 0]
        }
        let snapshots = [base, newTime, end].map { date -> [String: Any] in
            ["sessionID": session.id.uuidString, "observedAt": date.timeIntervalSinceReferenceDate,
             "contentKind": "track", "contentID": "new", "progressMs": 1000, "isPlaying": true]
        }
        let file = try writeBackup(sessions: [], plays: [], locations: locations, snapshots: snapshots)
        defer { try? FileManager.default.removeItem(at: file) }
        let imported = try await RecordBackup.restore(from: file, container: container)
        XCTAssertEqual(imported.locations, 2)
        XCTAssertEqual(imported.snapshots, 2)
        let reader = ModelContext(container)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<LocationSample>()).first(where: { $0.timestamp == base })?.latitude, 35.5)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<PlaybackSnapshotRecord>()).first(where: { $0.observedAt == end })?.contentID,
                       "existing")
        let repeated = try await RecordBackup.restore(from: file, container: container)
        XCTAssertEqual(repeated.locations, 0)
        XCTAssertEqual(repeated.snapshots, 0)
    }

    func testLargeSparseRestoreAddsOnlyMissingDatesAcrossBatches() async throws {
        let container = try makeStore()
        let context = container.mainContext
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000.375)
        let session = RecordingSession(startedAt: base)
        let step = 7
        let requestedCount = 600
        let missingIndex = 220 * step
        let legacyIndex = 550 * step
        context.insert(session)
        for index in 0..<(requestedCount * step) where index != missingIndex {
            let time = base.addingTimeInterval(Double(index))
            context.insert(LocationSample(sessionID: session.id, timestamp: time, latitude: 35.5, longitude: 139,
                                          horizontalAccuracy: 3, speed: 0))
            let snapshot = PlaybackSnapshotRecord(sessionID: index == legacyIndex ? nil : session.id, observedAt: time,
                                                  contentKind: "track", contentID: "existing", progressMs: 250, isPlaying: true)
            if index == legacyIndex { snapshot.session = session }
            context.insert(snapshot)
        }
        try context.save()

        var locations: [[String: Any]] = []
        var snapshots: [[String: Any]] = []
        for index in (0..<requestedCount).reversed() {
            let time = base.timeIntervalSinceReferenceDate + Double(index * step)
            locations.append(["sessionID": session.id.uuidString, "timestamp": time,
                              "latitude": 10, "longitude": 139, "horizontalAccuracy": 3, "speed": 0])
            snapshots.append(["sessionID": session.id.uuidString, "observedAt": time, "contentKind": "track",
                              "contentID": "imported", "progressMs": 1000, "isPlaying": true])
        }
        var duplicate = locations[requestedCount - 1 - missingIndex / step]
        duplicate["latitude"] = -10
        locations.append(duplicate)
        let file = try writeBackup(sessions: [], plays: [], locations: locations, snapshots: snapshots)
        defer { try? FileManager.default.removeItem(at: file) }

        let imported = try await RecordBackup.restore(from: file, container: container)
        XCTAssertEqual(imported.locations, 1)
        XCTAssertEqual(imported.snapshots, 1)
        let missing = base.addingTimeInterval(Double(missingIndex))
        let legacy = base.addingTimeInterval(Double(legacyIndex))
        let reader = ModelContext(container)
        let newLocation = try reader.fetch(FetchDescriptor<LocationSample>(predicate: #Predicate { $0.timestamp == missing }))
        XCTAssertEqual(newLocation.map(\.latitude), [10])
        let storedSnapshot = try reader.fetch(FetchDescriptor<PlaybackSnapshotRecord>(predicate: #Predicate { $0.observedAt == legacy }))
        XCTAssertEqual(storedSnapshot.map(\.contentID), ["existing"])
        let repeated = try await RecordBackup.restore(from: file, container: container)
        XCTAssertEqual(repeated.locations, 0)
        XCTAssertEqual(repeated.snapshots, 0)
    }

    func testRestoreMergesArtworkCheckpointAndRejectsStaleRepairProgress() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = directory.appendingPathComponent("records.store")
        let checkpoint = store.appendingPathExtension("legacy-artwork-v1.json")
        let schema = Schema(PersistenceSchema.models)
        let container = try ModelContainer(for: schema, configurations: .init(schema: schema, url: store))
        let session = UUID()
        let oldID = UUID()
        var existing = play(oldID, session: session, title: "修復待ちの曲")
        existing["artworkURL"] = "musicKit://artwork/old"
        let first = try writeBackup(sessions: [], plays: [existing])
        defer { try? FileManager.default.removeItem(at: first) }
        _ = try await RecordBackup.restore(from: first, container: container)
        let oldWork = try LegacyArtworkRepair.load(in: container)
        XCTAssertEqual(oldWork.tracks, ["42": [oldID]])

        let restoredID = UUID()
        var restored = play(restoredID, session: session, title: "復元した曲")
        restored["artworkURL"] = "musicKit://artwork/new"
        var modern = play(UUID(), session: session, title: "修復不要の曲")
        modern["artworkURL"] = "https://example.test/current.jpg"
        var otherSource = play(UUID(), session: session, title: "カタログ外の曲")
        otherSource["trackID"] = "spotify:old"
        otherSource["artworkURL"] = "musicKit://artwork/old"
        let second = try writeBackup(sessions: [], plays: [restored, existing, modern, otherSource])
        defer { try? FileManager.default.removeItem(at: second) }
        let result = try await RecordBackup.restore(from: second, container: container)
        XCTAssertEqual(result.plays, 3)
        XCTAssertEqual(result.skippedPlays, 1)
        XCTAssertTrue(result.containsLegacyArtwork)

        LegacyArtworkRepair.saveRemaining([:], for: oldWork, in: container)
        // 再調査を呼ぶ前から、既存の候補と追加分が保存されている。
        let combined = try JSONDecoder().decode([String: [UUID]].self, from: Data(contentsOf: checkpoint))
        XCTAssertEqual(combined, ["42": [oldID, restoredID]])
        let repeated = try await RecordBackup.restore(from: second, container: container)
        XCTAssertFalse(repeated.containsLegacyArtwork)
        XCTAssertEqual(try LegacyArtworkRepair.load(in: container).tracks, combined)
    }

    func testExportsOnOneDayAndTheirShareFileKeepIndependentContents() async throws {
        let originalStore = try makeStore()
        let updatedStore = try makeStore()
        updatedStore.mainContext.insert(RecordingSession(startedAt: .distantPast))
        try updatedStore.mainContext.save()

        let first = try await RecordBackup.export(container: originalStore)
        let originalBytes = try Data(contentsOf: first.url)
        let share = try first.makeShareFile()
        defer { try? FileManager.default.removeItem(at: share.deletingLastPathComponent()) }
        let second = try await RecordBackup.export(container: updatedStore)

        XCTAssertEqual(first.url.lastPathComponent, second.url.lastPathComponent)
        XCTAssertNotEqual(first.url, second.url)
        XCTAssertNotEqual(first.url, share)
        XCTAssertEqual(try Data(contentsOf: first.url), originalBytes)
        XCTAssertEqual(try Data(contentsOf: share), originalBytes)
        XCTAssertEqual(first.summary.sessions, 0)
        XCTAssertEqual(second.summary.sessions, 1)

        let target = try makeStore()
        let restored = try await RecordBackup.restore(from: second.url, container: target)
        XCTAssertEqual(restored.sessions, 1)
        withExtendedLifetime(second) {}
    }

    private func makeStore() throws -> ModelContainer {
        let schema = Schema(PersistenceSchema.models)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: config)
    }

    private func play(_ id: UUID, session: UUID, title: String) -> [String: Any] {
        ["playID": id.uuidString, "sessionID": session.uuidString, "trackID": "42", "title": title, "artist": "Artist",
         "durationMs": 30_000, "sourceRaw": "appleMusic", "statusRaw": "processed", "observedAt": 1,
         "isEstimated": false, "isRecovered": false, "railStretchCount": 0, "railChecked": false, "routeData": "AQID"]
    }

    private func location(_ session: UUID, at time: Int, latitude: Double) -> [String: Any] {
        ["sessionID": session.uuidString, "timestamp": time, "latitude": latitude, "longitude": 139,
         "horizontalAccuracy": 3, "speed": 0]
    }

    private func snapshot(_ session: UUID, at time: Int, contentID: String) -> [String: Any] {
        ["sessionID": session.uuidString, "observedAt": time, "contentKind": "track", "contentID": contentID,
         "progressMs": 1000, "isPlaying": true]
    }

    private func writeBackup(sessions: [[String: Any]], plays: [[String: Any]], locations: [[String: Any]] = [],
                             snapshots: [[String: Any]] = []) throws -> URL {
        let contents = ["version": 1, "createdAt": 0, "sessions": sessions, "locations": locations,
                        "snapshots": snapshots, "plays": plays] as [String: Any]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try JSONSerialization.data(withJSONObject: contents).write(to: url)
        return url
    }
}
