import XCTest

@MainActor
final class PlaybackRequestsTests: XCTestCase {
    func testFasterSecondSelectionWinsEvenWhenFirstLookupIgnoresCancellation() async throws {
        let requests = PlaybackRequests()
        let started = expectation(description: "First selection requested its tracks")
        var finishLookup: CheckedContinuation<Void, Never>?
        var installed: [String] = []
        let first = Task {
            try await requests.run { request in
                await withCheckedContinuation {
                    finishLookup = $0
                    started.fulfill()
                }
                XCTAssertTrue(Task.isCancelled)
                try requests.check(request)
                installed.append("old album")
            }
        }
        await fulfillment(of: [started], timeout: 2)

        try await requests.run { request in
            try requests.check(request)
            installed.append("new song")
        }
        XCTAssertEqual(installed, ["new song"])
        finishLookup?.resume()
        guard case .failure(is CancellationError) = await first.result else {
            return XCTFail("The first selection must be cancelled")
        }
        XCTAssertEqual(installed, ["new song"])
    }

    func testLateFailureFromSupersededRequestIsCancellation() async throws {
        struct Unavailable: Error {}
        let requests = PlaybackRequests()
        let started = expectation(description: "First request is suspended")
        var complete: CheckedContinuation<Void, Never>?
        let first = Task {
            try await requests.run { _ in
                await withCheckedContinuation {
                    complete = $0
                    started.fulfill()
                }
                throw Unavailable()
            }
        }
        await fulfillment(of: [started], timeout: 2)
        _ = requests.begin()
        complete?.resume()
        guard case .failure(is CancellationError) = await first.result else {
            return XCTFail("A late network error must not be presented for an abandoned selection")
        }
    }

    func testCancellingCallerStopsItsPreparation() async {
        let requests = PlaybackRequests()
        let started = expectation(description: "Preparation started")
        let input = AsyncStream<Void>.makeStream()
        let caller = Task {
            try await requests.run { request in
                started.fulfill()
                for await _ in input.stream { break }
                XCTAssertTrue(Task.isCancelled)
                try requests.check(request)
            }
        }
        await fulfillment(of: [started], timeout: 2)
        caller.cancel()
        input.continuation.finish()
        guard case .failure(is CancellationError) = await caller.result else {
            return XCTFail("Cancelling the caller must stop preparation")
        }
    }

    func testCurrentRequestStillReportsItsError() async {
        struct Unavailable: Error {}
        let requests = PlaybackRequests()
        do {
            let _: Void = try await requests.run { _ in throw Unavailable() }
            XCTFail("The current request must report its error")
        } catch is Unavailable {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
