import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class InterruptedRecordingRecoveryTests: XCTestCase {
    private let date = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let noCoverage = "No coverage"

    func testRecoveryClosesSessionsAndReopensOnlyEligiblePlaysAcrossBatches() throws {
        let container = try makeStore()
        let writer = container.mainContext
        let withSamples = RecordingSession(startedAt: date)
        let withoutSamples = RecordingSession(startedAt: date)
        let closed = RecordingSession(startedAt: date)
        closed.endedAt = date + 10
        for session in [withSamples, withoutSamples, closed] { writer.insert(session) }
        for offset in [30.0, 20.0] {
            writer.insert(LocationSample(sessionID: withSamples.id, timestamp: date + offset, latitude: 35,
                                         longitude: 139, horizontalAccuracy: 10, speed: 0))
        }
        let pending = (0..<130).map { _ in makePlay(.pending, at: date, in: writer).playID }
        let playing = makePlay(.playing, at: date, in: writer)
        let eligible = makePlay(.failed, at: date, in: writer, failure: noCoverage)
        let old = makePlay(.failed, at: date - 1, in: writer, failure: noCoverage)
        let estimated = makePlay(.failed, at: date + 1, in: writer, failure: noCoverage)
        estimated.isEstimated = true
        let other = makePlay(.failed, at: date + 1, in: writer, failure: "Other")
        try writer.save()

        let result = try InterruptedRecordingRecovery.recover(in: container, retrySince: date, noCoverage: noCoverage)
        XCTAssertNil(result.saveError)
        XCTAssertTrue(result.didChangeRecords)
        XCTAssertEqual(result.pendingPlayIDs.count, 131)
        XCTAssertEqual(Set(result.pendingPlayIDs), Set(pending + [eligible.playID]))
        let reader = ModelContext(container)
        let plays = try readPlays(in: reader)
        XCTAssertEqual(plays[playing.playID]?.status, .discarded)
        XCTAssertEqual(plays[playing.playID]?.discardReason, .recordingStopped)
        XCTAssertEqual(plays[eligible.playID]?.status, .pending)
        for play in [old, estimated, other] { XCTAssertEqual(plays[play.playID]?.status, .failed) }
        let sessions = try reader.fetch(FetchDescriptor<RecordingSession>())
        let byID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        XCTAssertEqual(byID[withSamples.id]?.endedAt, date + 30)
        XCTAssertEqual(byID[withoutSamples.id]?.endedAt, date)
        XCTAssertEqual(byID[closed.id]?.endedAt, date + 10)

        let repeated = try InterruptedRecordingRecovery.recover(in: container, retrySince: date, noCoverage: noCoverage)
        XCTAssertNil(repeated.saveError)
        XCTAssertFalse(repeated.didChangeRecords)
        XCTAssertEqual(Set(repeated.pendingPlayIDs), Set(result.pendingPlayIDs))
    }

    func testUnavailableLocationsDoNotConsumeTheRetryForFailedPlays() throws {
        let container = try makeStore()
        let writer = container.mainContext
        let playing = makePlay(.playing, at: date, in: writer)
        let pending = makePlay(.pending, at: date - 1, in: writer)
        let failed = makePlay(.failed, at: date, in: writer, failure: noCoverage)
        try writer.save()

        let deferred = try InterruptedRecordingRecovery.recover(in: container, retrySince: nil, noCoverage: noCoverage)
        XCTAssertNil(deferred.saveError)
        XCTAssertEqual(deferred.pendingPlayIDs, [pending.playID])
        let first = try readPlays(in: ModelContext(container))
        XCTAssertEqual(first[playing.playID]?.status, .discarded)
        XCTAssertEqual(first[failed.playID]?.status, .failed)

        let retried = try InterruptedRecordingRecovery.recover(in: container, retrySince: date, noCoverage: noCoverage)
        XCTAssertNil(retried.saveError)
        XCTAssertEqual(Set(retried.pendingPlayIDs), [pending.playID, failed.playID])
        let saved = try readPlays(in: ModelContext(container))
        XCTAssertEqual(saved[failed.playID]?.status, .pending)
    }

    private func readPlays(in context: ModelContext) throws -> [UUID: TrackPlayRecord] {
        try Dictionary(uniqueKeysWithValues: context.fetch(FetchDescriptor<TrackPlayRecord>()).map { ($0.playID, $0) })
    }

    private func makePlay(_ status: TrackPlayStatus, at time: Date,
                          in context: ModelContext, failure: String? = nil) -> TrackPlayRecord {
        let track = TrackInfo(id: "recovery-fixture", title: "Fixture", artist: "Fixture", durationMs: 180_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: time)
        play.status = status
        play.failureReason = failure
        context.insert(play)
        return play
    }

    private func makeStore() throws -> ModelContainer {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: .init(schema: schema, url: folder.appending(path: "Records.store")))
    }
}
