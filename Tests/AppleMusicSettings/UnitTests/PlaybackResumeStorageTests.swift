import Foundation
import SoundWalkCore
import XCTest

final class PlaybackResumeStorageTests: XCTestCase {
    private let anchorKey = "appleMusic.resumeCheckpoint.v1"
    private let cursorKey = "appleMusic.resumeCursor.v1"
    private let positionKey = "appleMusic.resumePosition.v1"
    private let track = TrackInfo(id: "100", title: "Song", artist: "Artist", durationMs: 200_000)

    func testLegacyCheckpointAndPositionOnlySave() throws {
        let defaults = try makeDefaults()
        let ids = ["100", "200", "100"]
        let legacy = try XCTUnwrap(PlaybackResumeCheckpoint(track: track, ids: ids, index: 2,
                                                            positionMs: 12_000, libraryTrackIDs: ["200"]))
        defaults.set(try JSONEncoder().encode(legacy), forKey: anchorKey)

        var storage = PlaybackResumeStorage(defaults: defaults)
        XCTAssertEqual(storage.checkpoint, legacy)
        storage.save(track: track, ids: ids, index: 2, positionMs: 17_000, libraryTrackIDs: ["200"], force: false)
        XCTAssertEqual(storage.checkpoint, legacy)

        storage.save(track: track, ids: ids, index: 2, positionMs: 24_000, libraryTrackIDs: ["200"], force: false)
        let migratedAnchor = try XCTUnwrap(defaults.data(forKey: anchorKey))
        XCTAssertEqual(try JSONDecoder().decode(PlaybackResumeCheckpoint.self, from: migratedAnchor).positionMs, 24_000)
        storage.save(track: track, ids: ids, index: 2, positionMs: 34_000, libraryTrackIDs: ["200"], force: false)
        XCTAssertEqual(defaults.data(forKey: anchorKey), migratedAnchor)

        let restored = try XCTUnwrap(PlaybackResumeStorage(defaults: defaults).checkpoint)
        XCTAssertEqual(restored.positionMs, 34_000)
        XCTAssertEqual(restored.ids, ids)
        XCTAssertEqual(restored.index, 2)
        XCTAssertEqual(restored.libraryTrackIDs, ["200"])
    }

    func testNewQueueAndClearedQueueRejectOldPosition() throws {
        let defaults = try makeDefaults()
        var storage = PlaybackResumeStorage(defaults: defaults)
        storage.save(track: track, ids: ["100", "200"], index: 0, positionMs: 12_000, libraryTrackIDs: [], force: false)
        storage.save(track: track, ids: ["100", "200"], index: 0, positionMs: 35_000, libraryTrackIDs: [], force: false)
        let stalePosition = try XCTUnwrap(defaults.data(forKey: positionKey))

        storage.save(track: track, ids: ["200", "100"], index: 1, positionMs: 4_000, libraryTrackIDs: [], force: false)
        defaults.set(stalePosition, forKey: positionKey)
        var reopened = PlaybackResumeStorage(defaults: defaults)
        XCTAssertEqual(reopened.checkpoint?.positionMs, 4_000)
        XCTAssertEqual(reopened.checkpoint?.index, 1)

        reopened.save(track: track, ids: ["200", "100"], index: 1, positionMs: 4_500, libraryTrackIDs: [], force: true)
        XCTAssertEqual(PlaybackResumeStorage(defaults: defaults).checkpoint?.positionMs, 4_500)
        reopened.clear()
        XCTAssertNil(defaults.data(forKey: anchorKey))
        XCTAssertNil(defaults.data(forKey: positionKey))
        defaults.set(stalePosition, forKey: positionKey)
        XCTAssertNil(PlaybackResumeStorage(defaults: defaults).checkpoint)
    }

    func testTrackAdvanceReusesLargeQueueAndRestoresSecondOccurrence() throws {
        let defaults = try makeDefaults()
        let ids = [track.id] + (200...240).map(String.init) + [track.id]
        let duplicate = ids.count - 1
        var storage = PlaybackResumeStorage(defaults: defaults)
        storage.save(track: track, ids: ids, index: 0, positionMs: 8_000, libraryTrackIDs: ["225"], force: false)
        let anchor = try XCTUnwrap(defaults.data(forKey: anchorKey))
        storage.save(track: track, ids: ids, index: 0, positionMs: 22_000, libraryTrackIDs: ["225"], force: false)
        let previousPosition = try XCTUnwrap(defaults.data(forKey: positionKey))

        storage.save(track: track, ids: ids, index: duplicate, positionMs: 500, libraryTrackIDs: ["225"], force: false)
        let cursor = try XCTUnwrap(defaults.data(forKey: cursorKey))
        XCTAssertEqual(defaults.data(forKey: anchorKey), anchor)
        XCTAssertLessThan(cursor.count, anchor.count)
        let advanced = try XCTUnwrap(PlaybackResumeStorage(defaults: defaults).checkpoint)
        XCTAssertEqual(advanced.index, duplicate)
        XCTAssertEqual(advanced.positionMs, 500)
        XCTAssertEqual(advanced.ids, ids)
        XCTAssertEqual(advanced.libraryTrackIDs, ["225"])

        var reopened = PlaybackResumeStorage(defaults: defaults)
        reopened.save(track: track, ids: ids, index: duplicate, positionMs: 17_000, libraryTrackIDs: ["225"], force: false)
        XCTAssertEqual(defaults.data(forKey: cursorKey), cursor)
        XCTAssertEqual(PlaybackResumeStorage(defaults: defaults).checkpoint?.positionMs, 17_000)

        defaults.set(previousPosition, forKey: positionKey)
        XCTAssertEqual(PlaybackResumeStorage(defaults: defaults).checkpoint?.positionMs, 500)
        reopened.clear()
        XCTAssertNil(defaults.data(forKey: cursorKey))
        XCTAssertNil(PlaybackResumeStorage(defaults: defaults).checkpoint)
    }

    func testNewOrderOrLibraryChangesInvalidatePreviousCursorAndPosition() throws {
        let ids = [track.id] + (200...220).map(String.init)
        let other = TrackInfo(id: "200", title: "Next", artist: "Artist", durationMs: 200_000)
        for orderChanges in [false, true] {
            let defaults = try makeDefaults()
            var storage = PlaybackResumeStorage(defaults: defaults)
            storage.save(track: track, ids: ids, index: 0, positionMs: 0, libraryTrackIDs: [], force: false)
            let anchor = try XCTUnwrap(defaults.data(forKey: anchorKey))
            storage.save(track: other, ids: ids, index: 1, positionMs: 1_000, libraryTrackIDs: [], force: false)
            storage.save(track: other, ids: ids, index: 1, positionMs: 11_000, libraryTrackIDs: [], force: false)
            XCTAssertNotNil(defaults.data(forKey: cursorKey))
            XCTAssertNotNil(defaults.data(forKey: positionKey))

            let updatedIDs = orderChanges ? Array(ids.reversed()) : ids
            let libraries: Set<String> = orderChanges ? [] : [track.id]
            let index = try XCTUnwrap(updatedIDs.firstIndex(of: track.id))
            storage.save(track: track, ids: updatedIDs, index: index, positionMs: 2_000,
                         libraryTrackIDs: libraries, force: true)
            XCTAssertNotEqual(defaults.data(forKey: anchorKey), anchor)
            let reopened = try XCTUnwrap(PlaybackResumeStorage(defaults: defaults).checkpoint)
            XCTAssertEqual(reopened.index, index)
            XCTAssertEqual(reopened.track, track)
            XCTAssertEqual(reopened.positionMs, 2_000)
            XCTAssertEqual(reopened.ids, updatedIDs)
            XCTAssertEqual(reopened.libraryTrackIDs, libraries)
        }
    }

    func testShortQueueTrackChangeKeepsSelfContainedCheckpoint() throws {
        let defaults = try makeDefaults()
        let next = TrackInfo(id: "200", title: "Next", artist: "Artist", durationMs: 90_000)
        let ids = [track.id, next.id]
        var storage = PlaybackResumeStorage(defaults: defaults)
        storage.save(track: track, ids: ids, index: 0, positionMs: 500, libraryTrackIDs: [], force: false)
        storage.save(track: next, ids: ids, index: 1, positionMs: 600, libraryTrackIDs: [], force: false)
        XCTAssertNil(defaults.data(forKey: cursorKey))
        XCTAssertEqual(PlaybackResumeStorage(defaults: defaults).checkpoint?.track, next)
        XCTAssertEqual(PlaybackResumeStorage(defaults: defaults).checkpoint?.positionMs, 600)
    }

    private func makeDefaults() throws -> UserDefaults {
        let suite = "soundwalk.test.playback-resume.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }
}
