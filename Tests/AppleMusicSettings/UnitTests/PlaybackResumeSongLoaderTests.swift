import Foundation
import SoundWalkCore
import XCTest

final class PlaybackResumeSongLoaderTests: XCTestCase {
    private actor Requests {
        private var started: [PlaybackResumeSongLoader.Batch] = []
        private var active = 0
        private var peak = 0
        private let unavailable: Set<String>

        init(unavailable: Set<String> = []) { self.unavailable = unavailable }

        func fetch(_ batch: PlaybackResumeSongLoader.Batch) async throws -> [String: String] {
            started.append(batch)
            active += 1
            peak = max(peak, active)
            defer { active -= 1 }
            try await Task.sleep(for: .milliseconds(25))
            return Dictionary(uniqueKeysWithValues: batch.ids.filter { !unavailable.contains($0) }.map { ($0, $0) })
        }

        func observations() -> (batches: [PlaybackResumeSongLoader.Batch], peak: Int) { (started, peak) }
    }

    private static func isCatalogID(_ id: String) -> Bool { id.allSatisfy(\.isNumber) }

    private func checkpoint() throws -> PlaybackResumeCheckpoint {
        let ids = ["100"] + (1000..<1250).map(String.init) + (0..<80).map { "i.\($0)" } + ["100"]
        let track = TrackInfo(id: "100", title: "Song", artist: "Artist", durationMs: 180_000)
        return try XCTUnwrap(PlaybackResumeCheckpoint(track: track, ids: ids, index: ids.count - 1,
                                                        positionMs: 12_000, libraryTrackIDs: ["100"]))
    }

    @MainActor
    func testFetchesBothSourcesWithBoundedConcurrencyAndPreservesSavedOccurrences() async throws {
        let checkpoint = try checkpoint()
        let requests = Requests(unavailable: ["1005"])
        let found: [String: String] = try await PlaybackResumeSongLoader.load(
            checkpoint: checkpoint, isCatalogID: Self.isCatalogID, isCurrent: { true }
        ) { try await requests.fetch($0) }

        let evidence = await requests.observations()
        XCTAssertGreaterThan(evidence.peak, 1)
        XCTAssertLessThanOrEqual(evidence.peak, 3)
        XCTAssertTrue(evidence.batches.allSatisfy { (1...50).contains($0.ids.count) })
        let started = evidence.batches.flatMap(\.ids)
        XCTAssertEqual(started.count, Set(started).count)
        XCTAssertEqual(Set(started), Set(checkpoint.ids))
        let first = try XCTUnwrap(evidence.batches.prefix(3).first { $0.ids.first == checkpoint.track.id })
        XCTAssertTrue(first.isLibrary)
        XCTAssertTrue(evidence.batches.prefix(3).contains { !$0.isLibrary })

        let order = try XCTUnwrap(checkpoint.restoredOrder(available: Set(found.keys)))
        XCTAssertEqual(order.ids, checkpoint.ids.filter { $0 != "1005" })
        XCTAssertEqual(order.index, order.ids.count - 1)
    }

    @MainActor
    func testUnavailableCurrentTrackStopsRemainingRequests() async throws {
        let checkpoint = try checkpoint()
        let requests = Requests(unavailable: [checkpoint.track.id])
        do {
            let _: [String: String] = try await PlaybackResumeSongLoader.load(
                checkpoint: checkpoint, isCatalogID: Self.isCatalogID, isCurrent: { true }
            ) { try await requests.fetch($0) }
            XCTFail("A queue with a missing current track must fail")
        } catch PlaybackResumeSongLoader.LoadError.missingCurrentTrack {
            let evidence = await requests.observations()
            XCTAssertLessThanOrEqual(evidence.batches.count, 3)
            XCTAssertTrue(evidence.batches.contains { $0.ids.first == checkpoint.track.id })
        }
    }

    @MainActor
    func testSupersededRequestStopsBeforeSchedulingMoreBatches() async throws {
        let checkpoint = try checkpoint()
        let requests = Requests()
        var checks = 0
        do {
            let _: [String: String] = try await PlaybackResumeSongLoader.load(
                checkpoint: checkpoint, isCatalogID: Self.isCatalogID, isCurrent: {
                    checks += 1
                    return checks == 1
                }
            ) { try await requests.fetch($0) }
            XCTFail("A superseded queue must not be returned")
        } catch is CancellationError {
            let evidence = await requests.observations()
            XCTAssertLessThanOrEqual(evidence.batches.count, 3)
        }
    }
}
