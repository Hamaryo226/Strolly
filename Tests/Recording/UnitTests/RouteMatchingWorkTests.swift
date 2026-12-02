import Foundation
import SoundWalkCore
import SwiftData
import XCTest

@MainActor
final class RouteMatchingWorkTests: XCTestCase {
    func testCandidateIDsKeepNewestFirstAndIncludeOnlyRoutesThatNeedWork() throws {
        let container = try makeStore()
        let context = container.mainContext
        let oldest = makePlay(status: .processed, in: context)
        let railOnly = makePlay(status: .processed, in: context)
        let newest = makePlay(status: .processed, in: context)
        let done = makePlay(status: .processed, in: context)
        let noRoute = makePlay(status: .processed, in: context)
        let pending = makePlay(status: .pending, in: context)
        let recent = Date()
        for (offset, row) in [oldest, railOnly, newest, done, noRoute, pending].enumerated() {
            row.observedAt = recent.addingTimeInterval(Double(offset))
        }
        oldest.routeData = Data([1])
        railOnly.routeData = Data([2])
        railOnly.roadMatch = .matched
        newest.rawRouteData = Data([3])
        done.roadMatch = .matched
        done.routeData = Data([4])
        done.railChecked = true
        pending.routeData = Data([5])
        try context.save()

        let newestID = newest.persistentModelID
        let oldestID = oldest.persistentModelID
        XCTAssertEqual(try RouteMatchingWork.candidateIDs(in: container, checksRails: false), [newestID, oldestID])
        XCTAssertEqual(try RouteMatchingWork.candidateIDs(in: container, checksRails: true),
                       [newestID, railOnly.persistentModelID, oldestID])
    }

    func testBatchIncludesOnlyRequestedProcessedRecords() throws {
        let container = try makeStore()
        let first = makePlay(status: .processed, in: container.mainContext)
        let second = makePlay(status: .processed, in: container.mainContext)
        let pending = makePlay(status: .pending, in: container.mainContext)
        _ = makePlay(status: .processed, in: container.mainContext)
        let removed = makePlay(status: .processed, in: container.mainContext)
        first.rawRouteData = Data([1, 2, 3])
        second.motionData = Data([4, 5, 6])
        try container.mainContext.save()
        let removedID = removed.persistentModelID
        container.mainContext.delete(removed)
        try container.mainContext.save()

        let firstID = first.persistentModelID
        let secondID = second.persistentModelID
        let result = try RouteMatchingWork.readInputs([firstID, pending.persistentModelID, removedID, secondID], in: container)
        XCTAssertEqual(Set(result.keys), [firstID, secondID])
        XCTAssertEqual(result[firstID]?.playID, first.playID)
        XCTAssertEqual(result[firstID]?.rawRouteData, first.rawRouteData)
        XCTAssertEqual(result[secondID]?.motionData, second.motionData)
    }

    func testPrefetchedCorrectionCannotOverwriteUpdatedOrRecreatedRecord() throws {
        let container = try makeStore()
        let context = container.mainContext
        let updated = makePlay(status: .processed, in: context)
        let deleted = makePlay(status: .processed, in: context)
        let unchanged = makePlay(status: .processed, in: context)
        try context.save()
        let updatedID = updated.persistentModelID
        let deletedID = deleted.persistentModelID
        let unchangedID = unchanged.persistentModelID
        let deletedPlayID = deleted.playID
        let inputs = try RouteMatchingWork.readInputs([updatedID, deletedID, unchangedID], in: container)
        updated.processedAt = Date().addingTimeInterval(30)
        context.delete(deleted)
        try context.save()

        let recreated = makePlay(status: .processed, in: context)
        recreated.playID = deletedPlayID
        try context.save()
        XCTAssertNotEqual(recreated.persistentModelID, deletedID)

        for id in [updatedID, deletedID, unchangedID] {
            let input = try XCTUnwrap(inputs[id])
            let checkComplete = RouteMatchingWork(revision: input.revision, motionData: nil, correction: nil)
            let result = checkComplete.save(recordID: id, in: container)
            if id == updatedID {
                guard case .stale = result else { return XCTFail("A newer correction must be read again") }
            }
        }

        let saved = try ModelContext(container).fetch(FetchDescriptor<TrackPlayRecord>())
        XCTAssertEqual(Set(saved.map(\.persistentModelID)), [updatedID, unchangedID, recreated.persistentModelID])
        XCTAssertFalse(try XCTUnwrap(saved.first { $0.persistentModelID == updatedID }).railChecked)
        XCTAssertFalse(try XCTUnwrap(saved.first { $0.playID == deletedPlayID }).railChecked)
        XCTAssertTrue(try XCTUnwrap(saved.first { $0.persistentModelID == unchangedID }).railChecked)
    }

    private func makeStore() throws -> ModelContainer {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let schema = Schema(PersistenceSchema.models)
        return try ModelContainer(for: schema, configurations: .init(schema: schema, url: folder.appending(path: "Records.store")))
    }

    private func makePlay(status: TrackPlayStatus, in context: ModelContext) -> TrackPlayRecord {
        let track = TrackInfo(id: "fixture", title: "Fixture", artist: "Fixture", durationMs: 180_000)
        let play = TrackPlayRecord(playID: UUID(), track: track, observedAt: Date())
        play.status = status
        context.insert(play)
        return play
    }
}
