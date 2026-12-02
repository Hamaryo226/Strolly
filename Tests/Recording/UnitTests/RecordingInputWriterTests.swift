import Foundation
import SQLite3
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class RecordingInputWriterTests: XCTestCase {
    func testRecoveryRestoresStagedLocationsAndSkipsAlreadySavedEntries() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        let first = fixture.fix
        var writer: RecordingInputWriter? = RecordingInputWriter(container: fixture.container)
        writer?.stage(.location(fixture.sessionID, first), revision: 1) { _ in
            XCTFail("The first location should have been journaled")
        }
        writer?.stage(.location(fixture.sessionID, first), revision: 2) { _ in
            XCTFail("The second location should have been journaled")
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer!.readTrail(day: .init(start: fixture.date.addingTimeInterval(-1), duration: 3), limit: 10, gap: 60) {
                XCTAssertNotNil($0)
                continuation.resume()
            }
        }
        XCTAssertEqual(try fixture.savedRevisions(), [])
        XCTAssertEqual(try Data(contentsOf: fixture.journalURL).count, 128)
        writer = nil

        let restored = await RecordingInputWriter(container: fixture.container).flush()
        XCTAssertNil(restored.error)
        XCTAssertTrue(restored.restoredJournal)
        XCTAssertEqual(try fixture.savedRevisions(), [1, 2])

        // Simulate an exit after SQLite commits, before file cleanup, with an incomplete last write.
        do {
            let stale = PendingLocationJournal(url: fixture.journalURL)
            try stale.append(.init(sessionID: fixture.sessionID, revision: 2, fix: first))
            try stale.append(.init(sessionID: fixture.sessionID, revision: 3, fix: first))
            let invalidTime = TimedCoordinate(timestamp: Date(timeIntervalSinceReferenceDate: .nan),
                                              coordinate: first.point.coordinate)
            try stale.append(.init(sessionID: fixture.sessionID, revision: 4,
                                   fix: .init(point: invalidTime, accuracy: first.accuracy, speed: first.speed)))
        }
        let file = try FileHandle(forWritingTo: fixture.journalURL)
        _ = try file.seekToEnd()
        try file.write(contentsOf: Data(repeating: 0, count: 7))
        try file.close()

        let replayed = await RecordingInputWriter(container: fixture.container).flush()
        XCTAssertNil(replayed.error)
        XCTAssertEqual(try fixture.savedRevisions(), [1, 2, 3])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalURL.path))
    }

    func testJournalFailurePersistsNewLocationsAndPreventsUnsafeDeletion() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: fixture.journalURL, withIntermediateDirectories: false)
        let writer = RecordingInputWriter(container: fixture.container)

        let result = await withCheckedContinuation { (continuation: CheckedContinuation<RecordingInputWriter.WriteResult, Never>) in
            writer.stage(.location(fixture.sessionID, fixture.fix), revision: 1) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertNil(result.error)
        XCTAssertFalse(result.restoredJournal)
        XCTAssertEqual(try fixture.savedRevisions(), [1])
        XCTAssertNotNil(writer.flushSynchronously().error)
    }

    func testLocationBatchSurvivesRestartAndPreservesTheOriginalInputOrder() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        let fixes: [RecordingInputWriter.Fix] = (0..<260).map { index in
            let timestamp = fixture.date.addingTimeInterval(Double(index + 1))
            let coordinate = GeoPoint(latitude: 35 + Double(index) / 100_000, longitude: 139)
            let point = TimedCoordinate(timestamp: timestamp, coordinate: coordinate)
            return RecordingInputWriter.Fix(point: point, accuracy: Double(index % 12) + 1, speed: Double(index % 9))
        }
        var writer: RecordingInputWriter? = RecordingInputWriter(container: fixture.container)
        writer?.stage(.location(fixture.sessionID, fixture.fix), revision: 1) { _ in XCTFail("Expected journal write") }
        writer?.stage(.playback(fixture.sessionID, .init(observedAt: fixture.date, content: nil)), revision: 2) { _ in
            XCTFail("Expected the playback stage to remain buffered")
        }
        writer?.stageLocations(fixes, sessionID: fixture.sessionID, firstRevision: 3) { _ in XCTFail("Expected journal write") }
        let expected = [1] + Array(3...262)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer!.readTrail(day: .init(start: fixture.date, duration: 300), limit: 300, gap: 60) {
                XCTAssertEqual($0?.pointCount, expected.count)
                continuation.resume()
            }
        }
        XCTAssertEqual(try fixture.savedRevisions(), [])
        let journal = PendingLocationJournal(url: fixture.journalURL)
        let entries = try journal.entries()
        XCTAssertEqual(entries.map(\.revision), expected)
        XCTAssertEqual(entries.dropFirst().map(\.fix.point), fixes.map(\.point))
        XCTAssertEqual(entries.dropFirst().map(\.fix.accuracy), fixes.map(\.accuracy))
        XCTAssertEqual(entries.dropFirst().map(\.fix.speed), fixes.map(\.speed))
        writer = nil

        let recovered = await RecordingInputWriter(container: fixture.container).flush()
        XCTAssertTrue(recovered.restoredJournal)
        XCTAssertNil(recovered.error)
        XCTAssertEqual(recovered.saves, 1)
        XCTAssertEqual(try fixture.savedRevisions(), expected)
    }

    func testLocationBatchFallsBackToSavingAllFixesWhenJournalIsUnavailable() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: fixture.journalURL, withIntermediateDirectories: false)
        let writer = RecordingInputWriter(container: fixture.container)
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<RecordingInputWriter.WriteResult, Never>) in
            writer.stageLocations([fixture.fix, fixture.fix, fixture.fix], sessionID: fixture.sessionID, firstRevision: 1) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertNil(result.error)
        XCTAssertFalse(result.restoredJournal)
        XCTAssertEqual(result.saves, 1)
        XCTAssertEqual(result.committedRevision, 3)
        XCTAssertEqual(try fixture.savedRevisions(), [1, 2, 3])
    }

    func testAwaitedFlushReportsUnreadableJournalAfterSavingPlayback() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: fixture.journalURL, withIntermediateDirectories: false)
        let writer = RecordingInputWriter(container: fixture.container)
        let snapshot = PlaybackSnapshot(observedAt: fixture.date, content: nil)
        writer.stage(.playback(fixture.sessionID, snapshot), revision: 1) { _ in
            XCTFail("Staging playback does not write to the location journal")
        }

        let written = await writer.flush(retryOnFailure: true)
        XCTAssertNotNil(written.error)
        XCTAssertFalse(written.restoredJournal)
        XCTAssertEqual(written.committedRevision, 1)
        XCTAssertEqual(written.saves, 1)
        let context = ModelContext(fixture.container)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<PlaybackSnapshotRecord>()), 1)

        try FileManager.default.removeItem(at: fixture.journalURL)
        let recovered = await writer.flush(retryOnFailure: true)
        XCTAssertNil(recovered.error)
        XCTAssertTrue(recovered.restoredJournal)
        XCTAssertEqual(recovered.committedRevision, 1)
        XCTAssertEqual(recovered.saves, 1)
    }

    func testRecoveryKeepsMissingRevisionsAndSkipsOnlySavedOrRepeatedInputs() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        do {
            let writer = RecordingInputWriter(container: fixture.container)
            writer.stage(.location(fixture.sessionID, fixture.fix), revision: 2) { _ in XCTFail("Expected journal write") }
            let saved = await writer.flush()
            XCTAssertNil(saved.error)
        }

        let missingSession = UUID()
        do {
            let journal = PendingLocationJournal(url: fixture.journalURL)
            for revision in 1...260 {
                // 1 と 2 は同時刻。3 以降は入力番号と逆順の時刻を多数含める。
                let timestamp = revision < 3 ? fixture.date : fixture.date.addingTimeInterval(Double(-revision))
                let point = TimedCoordinate(timestamp: timestamp,
                                            coordinate: GeoPoint(latitude: 35.67, longitude: 139.77 + Double(revision) / 10_000))
                let fix = RecordingInputWriter.Fix(point: point, accuracy: 5, speed: -1)
                try journal.append(.init(sessionID: fixture.sessionID, revision: revision, fix: fix))
                if revision == 1 {
                    try journal.append(.init(sessionID: fixture.sessionID, revision: revision, fix: fix))
                    try journal.append(.init(sessionID: missingSession, revision: revision, fix: fix))
                }
            }
        }

        let restored = await RecordingInputWriter(container: fixture.container).flush()
        XCTAssertNil(restored.error)
        let samples = try ModelContext(fixture.container).fetch(
            FetchDescriptor<LocationSample>(sortBy: [SortDescriptor(\.journalRevision)]))
        XCTAssertEqual(samples.compactMap(\.journalRevision), Array(1...260))
        XCTAssertTrue(samples.allSatisfy { $0.sessionID == fixture.sessionID })
        XCTAssertEqual(samples.first?.timestamp, fixture.date)
        XCTAssertEqual(try XCTUnwrap(samples.first).longitude, 139.7701, accuracy: 1e-10)
        XCTAssertEqual(samples.first?.speed, -1)
        XCTAssertEqual(samples.last?.timestamp, fixture.date.addingTimeInterval(-260))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalURL.path))
    }

    func testTrailSeparatesSavedAndBufferedRecordingSessions() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        let secondSession = RecordingSession(startedAt: fixture.date.addingTimeInterval(10))
        let context = fixture.container.mainContext
        context.insert(secondSession)
        try context.save()

        let writer = RecordingInputWriter(container: fixture.container)
        func stage(_ index: Int, sessionID: UUID) -> GeoPoint {
            let coordinate = GeoPoint(latitude: 35.67, longitude: 139.77 + Double(index) * 0.001)
            let point = TimedCoordinate(timestamp: fixture.date.addingTimeInterval(Double(index * 5)),
                                        coordinate: coordinate)
            writer.stage(.location(sessionID, .init(point: point, accuracy: 4, speed: 1.4)), revision: index + 1) { result in
                XCTAssertNil(result.error)
            }
            return coordinate
        }
        let saved = [stage(0, sessionID: fixture.sessionID), stage(1, sessionID: fixture.sessionID)]
        let written = await writer.flush()
        XCTAssertNil(written.error)
        let buffered = [stage(2, sessionID: secondSession.id), stage(3, sessionID: secondSession.id)]

        let day = DateInterval(start: fixture.date.addingTimeInterval(-1), duration: 60)
        let trail = await withCheckedContinuation { continuation in
            writer.readTrail(day: day, limit: 10, gap: 120) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(try XCTUnwrap(trail).lines.map(Array.init), [saved, buffered])
    }

    func testTrailAssemblyDoesNotBlockSavingAndUsesTheInputsAtReadTime() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        let assembly = DispatchQueue(label: "test.recording-trail", qos: .utility)
        let resumeAssembly = DispatchSemaphore(value: 0)
        assembly.async { resumeAssembly.wait() }
        defer { resumeAssembly.signal() }
        let writer = RecordingInputWriter(container: fixture.container, trailAssemblyQueue: assembly)

        func stage(_ index: Int) -> GeoPoint {
            let coordinate = GeoPoint(latitude: 35.67, longitude: 139.77 + Double(index) * 0.001)
            let point = TimedCoordinate(timestamp: fixture.date.addingTimeInterval(Double(index)), coordinate: coordinate)
            writer.stage(.location(fixture.sessionID, .init(point: point, accuracy: 4, speed: 1.4)), revision: index + 1) {
                XCTAssertNil($0.error)
            }
            return coordinate
        }

        let saved = stage(0)
        let firstSave = await writer.flush()
        XCTAssertNil(firstSave.error)
        let pending = stage(1)
        let loaded = expectation(description: "The trail includes the inputs accepted before the read")
        var read: RecordingTrail?
        let day = DateInterval(start: fixture.date.addingTimeInterval(-1), duration: 60)
        writer.readTrail(day: day, limit: 10, gap: 120) {
            read = $0
            loaded.fulfill()
        }

        let later = stage(2)
        let written = expectation(description: "The added point is saved while trail assembly waits")
        let save = Task {
            let result = await writer.flush()
            XCTAssertNil(result.error)
            XCTAssertEqual(result.committedRevision, 3)
            written.fulfill()
        }
        await fulfillment(of: [written], timeout: 5)
        resumeAssembly.signal()
        await fulfillment(of: [loaded], timeout: 5)
        await save.value

        XCTAssertEqual(try XCTUnwrap(read).lines.map(Array.init), [[saved, pending]])
        let refreshed = await withCheckedContinuation { continuation in
            writer.readTrail(day: day, limit: 10, gap: 120) { continuation.resume(returning: $0) }
        }
        XCTAssertEqual(try XCTUnwrap(refreshed).lines.map(Array.init), [[saved, pending, later]])
    }

    func testDeletingSessionRemovesItsInputsAcrossStorageFormats() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        let context = fixture.container.mainContext
        let retained = RecordingSession(startedAt: fixture.date)
        context.insert(retained)
        let removedID = fixture.sessionID
        let descriptor = FetchDescriptor<RecordingSession>(predicate: #Predicate { $0.id == removedID })
        let removed = try XCTUnwrap(context.fetch(descriptor).first)
        let track = TrackInfo(id: "track", title: "Song", artist: "Artist", durationMs: 180_000)
        var playsBySession: [UUID: Set<UUID>] = [:]
        for session in [removed, retained] {
            let legacy = PlaybackSnapshotRecord(observedAt: fixture.date, contentKind: "track",
                                                contentID: "legacy", progressMs: 1000, isPlaying: true)
            context.insert(legacy)
            legacy.session = session

            let legacyPlay = TrackPlayRecord(playID: UUID(), track: track, observedAt: fixture.date)
            context.insert(legacyPlay)
            legacyPlay.session = session
            let newPlay = TrackPlayRecord(playID: UUID(), track: track, observedAt: fixture.date, sessionID: session.id)
            context.insert(newPlay)
            playsBySession[session.id] = [legacyPlay.playID, newPlay.playID]
        }
        try context.save()

        let writer = RecordingInputWriter(container: fixture.container)
        for (index, id) in [fixture.sessionID, retained.id].enumerated() {
            writer.stage(.location(id, fixture.fix), revision: index * 2 + 1) { result in
                XCTAssertNil(result.error)
            }
            let snapshot = PlaybackSnapshot(observedAt: fixture.date.addingTimeInterval(12), content: .other(id: "live"),
                                            progressMs: 12_000, isPlaying: true)
            writer.stage(.playback(id, snapshot), revision: index * 2 + 2) { result in
                XCTAssertNil(result.error)
            }
        }
        let saved = await writer.flush()
        XCTAssertNil(saved.error)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<LocationSample>()), 2)
        let allSnapshots = FetchDescriptor<PlaybackSnapshotRecord>(sortBy: [SortDescriptor(\.observedAt)])
        let live = try ModelContext(fixture.container).fetch(allSnapshots).filter { $0.contentID == "live" }
        XCTAssertEqual(Set(live.compactMap(\.sessionID)), [removedID, retained.id])
        XCTAssertTrue(live.allSatisfy { $0.session == nil && $0.progressMs == 12_000 && $0.isPlaying })

        let deletedPlays = try removed.deleteWithInputs(in: context)
        XCTAssertEqual(Set(deletedPlays), playsBySession[removedID])
        try context.save()

        let reader = ModelContext(fixture.container)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<LocationSample>()).map(\.sessionID), [retained.id])
        XCTAssertEqual(try reader.fetch(FetchDescriptor<RecordingSession>()).map(\.id), [retained.id])
        let remaining = try reader.fetch(allSnapshots)
        XCTAssertEqual(remaining.map(\.contentID), ["legacy", "live"])
        XCTAssertEqual(remaining.map(\.owningSessionID), [retained.id, retained.id])
        let remainingPlays = try reader.fetch(FetchDescriptor<TrackPlayRecord>())
        XCTAssertEqual(Set(remainingPlays.map(\.playID)), playsBySession[retained.id])
        XCTAssertEqual(remainingPlays.compactMap(\.owningSessionID), [retained.id, retained.id])
    }

    func testDayDeletionRollsBackAllRecordsWhenStoreRejectsASnapshot() async throws {
        let fixture = try Fixture()
        addTeardownBlock { [directory = fixture.directory] in
            try FileManager.default.removeItem(at: directory)
        }
        let day = DateInterval(start: fixture.date, duration: 86_400)
        let dates = [day.start.addingTimeInterval(-1), day.start, day.end.addingTimeInterval(-1), day.end]
        let context = fixture.container.mainContext
        let track = TrackInfo(id: "track", title: "Song", artist: "Artist", durationMs: 180_000)
        var targetedPlays = Set<UUID>()
        for date in dates {
            let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: date, sessionID: fixture.sessionID)
            context.insert(play)
            if date >= day.start && date < day.end { targetedPlays.insert(play.playID) }
            context.insert(LocationSample(sessionID: fixture.sessionID, timestamp: date, latitude: 35.67,
                                          longitude: 139.77, horizontalAccuracy: 4, speed: 1.4))
            context.insert(PlaybackSnapshotRecord(.init(observedAt: date, content: .track(track)), sessionID: fixture.sessionID))
        }
        try context.save()

        let writer = RecordingInputWriter(container: fixture.container)
        writer.stage(.location(fixture.sessionID, fixture.fix), revision: 1) { _ in XCTFail("Expected journal write") }
        writer.stage(.playback(fixture.sessionID, .init(observedAt: day.start, content: .track(track))), revision: 2) { _ in }
        // 整数オーバーフローで、このDELETEだけをSQLiteの実行エラーにする。
        try fixture.executeSQLite("""
            CREATE TRIGGER deny_snapshot_delete BEFORE DELETE ON ZPLAYBACKSNAPSHOTRECORD
            BEGIN SELECT abs(-9223372036854775808); END;
            """)
        do {
            _ = try await writer.deleteDay(day) { XCTAssertNil($0.error) }
            XCTFail("Deletion should fail")
        } catch {
            let reader = ModelContext(fixture.container)
            XCTAssertEqual(try reader.fetchCount(FetchDescriptor<TrackPlayRecord>()), 4)
            XCTAssertEqual(try reader.fetchCount(FetchDescriptor<LocationSample>()), 5)
            XCTAssertEqual(try reader.fetchCount(FetchDescriptor<PlaybackSnapshotRecord>()), 5)
        }

        try fixture.executeSQLite("DROP TRIGGER deny_snapshot_delete;")
        let deleted = try await writer.deleteDay(day) { XCTAssertNil($0.error) }
        XCTAssertEqual(Set(deleted), targetedPlays)
        let replay = await RecordingInputWriter(container: fixture.container).flush()
        XCTAssertNil(replay.error)
        let reader = ModelContext(fixture.container)
        let outside = [dates[0], day.end]
        XCTAssertEqual(try reader.fetch(FetchDescriptor<TrackPlayRecord>()).map(\.observedAt).sorted(), outside)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<LocationSample>()).map(\.timestamp).sorted(), outside)
        XCTAssertEqual(try reader.fetch(FetchDescriptor<PlaybackSnapshotRecord>()).map(\.observedAt).sorted(), outside)
        XCTAssertEqual(try reader.fetchCount(FetchDescriptor<RecordingSession>()), 1)
    }

    @MainActor
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let date = Date()
        let sessionID = UUID()
        let storeURL: URL
        let journalURL: URL
        let container: ModelContainer

        init() throws {
            storeURL = directory.appendingPathComponent("Recording.store")
            journalURL = storeURL.appendingPathExtension("pending-locations-v1")
            let schema = Schema(PersistenceSchema.models)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            container = try ModelContainer(for: schema, configurations: [.init(schema: schema, url: storeURL)])
            let context = container.mainContext
            context.insert(RecordingSession(id: sessionID, startedAt: date))
            try context.save()
        }

        var fix: RecordingInputWriter.Fix {
            .init(point: TimedCoordinate(timestamp: date, coordinate: GeoPoint(latitude: 35.67, longitude: 139.77)),
                  accuracy: 4, speed: 1.4)
        }

        func savedRevisions() throws -> [Int] {
            let id = sessionID
            let descriptor = FetchDescriptor<LocationSample>(
                predicate: #Predicate { $0.sessionID == id }, sortBy: [SortDescriptor(\.journalRevision)])
            return try ModelContext(container).fetch(descriptor).compactMap(\.journalRevision)
        }

        func executeSQLite(_ sql: String) throws {
            var connection: OpaquePointer?
            XCTAssertEqual(sqlite3_open_v2(storeURL.path, &connection, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
            defer { sqlite3_close(connection) }
            let database = try XCTUnwrap(connection)
            sqlite3_busy_timeout(database, 2_000)
            let status = sqlite3_exec(database, sql, nil, nil, nil)
            XCTAssertEqual(status, SQLITE_OK, String(cString: sqlite3_errmsg(database)))
        }

    }
}
