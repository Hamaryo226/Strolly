import XCTest

@MainActor
final class SharedMusicRequestsTests: XCTestCase {
    func testReturningToTheSameQueryReusesTheRequest() async throws {
        let requests = SharedMusicRequests<String, Int>(idleDelay: .seconds(2))
        let response = AsyncStream<Int>.makeStream()
        defer { response.continuation.finish() }
        let started = expectation(description: "Started the first request")
        let first = Task {
            try await requests.value(for: "catalog:GENE") {
                started.fulfill()
                for await value in response.stream { return value }
                throw CancellationError()
            }
        }
        await fulfillment(of: [started], timeout: 2)
        first.cancel()
        await assertCancelled(first)
        XCTAssertTrue(requests.isRunning("catalog:GENE"))

        let editedQueryStarted = expectation(description: "Started the edited query")
        let editedQuery = Task {
            try await requests.value(for: "catalog:GENEX") {
                editedQueryStarted.fulfill()
                try await Task.sleep(for: .seconds(5))
                return -1
            }
        }
        defer {
            editedQuery.cancel()
            requests.cancel { _ in true }
        }
        await fulfillment(of: [editedQueryStarted], timeout: 2)

        let joined = expectation(description: "Returned to the same query")
        let second = Task {
            joined.fulfill()
            return try await requests.value(for: "catalog:GENE") {
                XCTFail("The original request should be reused")
                return -1
            }
        }
        await fulfillment(of: [joined], timeout: 2)
        response.continuation.yield(42)
        let value = try await second.value
        XCTAssertEqual(value, 42)
        XCTAssertFalse(requests.isRunning("catalog:GENE"))
        XCTAssertTrue(requests.isRunning("catalog:GENEX"))
    }

    func testAbandonedRequestStopsAfterTheIdleDelay() async {
        let requests = SharedMusicRequests<String, Int>(idleDelay: .milliseconds(40))
        let started = expectation(description: "Started the request")
        let stopped = expectation(description: "Cancelled the abandoned work")
        let listener = Task {
            try await requests.value(for: "catalog:GENE") {
                started.fulfill()
                do {
                    try await Task.sleep(for: .seconds(5))
                    return 42
                } catch {
                    stopped.fulfill()
                    throw error
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        listener.cancel()
        await assertCancelled(listener)
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertFalse(requests.isRunning("catalog:GENE"))
    }

    func testLateResultFromCancelledRequestCannotFinishItsReplacement() async throws {
        let requests = SharedMusicRequests<String, Int>()
        let firstStarted = expectation(description: "Started the first request")
        let firstReturned = expectation(description: "Received the late result")
        var finishFirst: CheckedContinuation<Int, Never>?
        defer { finishFirst?.resume(returning: -1) }
        let first = Task {
            try await requests.value(for: "library:GENE") {
                let value = await withCheckedContinuation {
                    finishFirst = $0
                    firstStarted.fulfill()
                }
                firstReturned.fulfill()
                return value
            }
        }
        await fulfillment(of: [firstStarted], timeout: 2)
        requests.cancel { $0 == "library:GENE" }
        await assertCancelled(first)

        let secondStarted = expectation(description: "Started the replacement request")
        let response = AsyncStream<Int>.makeStream()
        defer { response.continuation.finish() }
        let second = Task {
            try await requests.value(for: "library:GENE") {
                secondStarted.fulfill()
                for await value in response.stream { return value }
                throw CancellationError()
            }
        }
        await fulfillment(of: [secondStarted], timeout: 2)
        finishFirst?.resume(returning: -1)
        finishFirst = nil
        await fulfillment(of: [firstReturned], timeout: 2)
        XCTAssertTrue(requests.isRunning("library:GENE"))
        response.continuation.yield(42)
        let value = try await second.value
        XCTAssertEqual(value, 42)
    }

    func testConcurrentListenersUseOneLoadAndCanCancelIndependently() async throws {
        let requests = SharedMusicRequests<String, Int>()
        let response = AsyncStream<Int>.makeStream()
        defer { response.continuation.finish() }
        let key = "1234"
        var loads = 0
        let started = expectation(description: "Started loading the track")
        let first = Task {
            try await requests.value(for: key) {
                loads += 1
                started.fulfill()
                for await value in response.stream { return value }
                throw CancellationError()
            }
        }
        await fulfillment(of: [started], timeout: 2)

        let joined = expectation(description: "Other callers joined the same load")
        joined.expectedFulfillmentCount = 8
        let followers = (0..<8).map { _ in
            Task {
                joined.fulfill()
                return try await requests.value(for: key) {
                    loads += 1
                    return -1
                }
            }
        }
        await fulfillment(of: [joined], timeout: 2)
        first.cancel()
        await assertCancelled(first)
        XCTAssertTrue(requests.isRunning(key))
        response.continuation.yield(42)
        for follower in followers {
            let value = try await follower.value
            XCTAssertEqual(value, 42)
        }
        XCTAssertEqual(loads, 1)
        XCTAssertFalse(requests.isRunning(key))
    }

    func testCancellingTheLastListenerImmediatelyAllowsARetry() async throws {
        let requests = SharedMusicRequests<String, Int>()
        let key = "1234"
        let started = expectation(description: "Started a request")
        let stopped = expectation(description: "Cancelled the request")
        let listener = Task {
            try await requests.value(for: key) {
                started.fulfill()
                do {
                    try await Task.sleep(for: .seconds(5))
                    return -1
                } catch {
                    stopped.fulfill()
                    throw error
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        listener.cancel()
        await assertCancelled(listener)
        XCTAssertFalse(requests.isRunning(key))
        let replacement = try await requests.value(for: key) { 42 }
        XCTAssertEqual(replacement, 42)
        await fulfillment(of: [stopped], timeout: 2)
    }

    private func assertCancelled(_ task: Task<Int, Error>, file: StaticString = #filePath, line: UInt = #line) async {
        let finished = expectation(description: "The listener stops waiting")
        var wasCancelled = false
        Task {
            if case .failure(let error) = await task.result { wasCancelled = error is CancellationError }
            finished.fulfill()
        }
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertTrue(wasCancelled, file: file, line: line)
    }
}
