import XCTest

@MainActor
final class MusicPlaylistTrackPagesTests: XCTestCase {
    func testRevisionChangeDuringResponseStopsBeforeFetchingAnotherPage() async {
        let startingRevision = 7
        var revision = startingRevision
        var requested = 0

        do {
            _ = try await MusicPlaylistTrackPages.collect(Array(0..<100)) {
                guard revision == startingRevision else { throw CancellationError() }
            } nextPage: { _ in
                requested += 1
                revision += 1
                return Array(100..<200)
            }
            XCTFail("An obsolete playlist should not be returned")
        } catch is CancellationError {
            XCTAssertEqual(requested, 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancelledRequestDoesNotFollowAnotherPageAfterALateReply() async {
        let started = expectation(description: "Request for the second page started")
        var reply: CheckedContinuation<[Int]?, Never>?
        var requested = 0
        let load = Task {
            try await MusicPlaylistTrackPages.collect(Array(0..<100), checkRevision: {}) { _ in
                requested += 1
                guard requested == 1 else { return nil }
                return await withCheckedContinuation {
                    reply = $0
                    started.fulfill()
                }
            }
        }

        await fulfillment(of: [started], timeout: 2)
        load.cancel()
        reply?.resume(returning: Array(100..<200))
        if case .failure(let error) = await load.result {
            XCTAssertTrue(error is CancellationError)
        } else {
            XCTFail("A cancelled playlist should not be returned")
        }
        XCTAssertEqual(requested, 1)
    }

    func testKeepsTrackOrderAndTheCompleteFinalFetchedPage() async throws {
        let pages = [Array(0..<180), Array(0..<180), Array(360..<540)]
        var next = 1

        let result = try await MusicPlaylistTrackPages.collect(pages[0], checkRevision: {}) { _ in
            guard pages.indices.contains(next) else { return nil }
            defer { next += 1 }
            return pages[next]
        }

        XCTAssertEqual(result, pages.flatMap { $0 })
        XCTAssertEqual(next, 3)
    }
}
