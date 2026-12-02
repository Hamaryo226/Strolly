import XCTest

@MainActor
final class MusicRecommendationRequestsTests: XCTestCase {
    func testRefillsAnAvailableSlotWithoutWaitingForTheOtherRequests() async {
        let inputs = Array(0..<6)
        let gates = inputs.map { _ in AsyncStream<Void>.makeStream() }
        let firstRequests = expectation(description: "The first three requests started")
        firstRequests.expectedFulfillmentCount = 3
        let nextRequest = expectation(description: "A fourth request started while two are still waiting")
        let activity = Activity()

        let load = Task {
            await MusicRecommendationRequests.loadInOrder(inputs, limit: 3) { index in
                await activity.start(index)
                if index < 3 { firstRequests.fulfill() }
                if index == 3 { nextRequest.fulfill() }
                for await _ in gates[index].stream { break }
                await activity.finish()
                return index * 10
            }
        }
        await fulfillment(of: [firstRequests], timeout: 2)
        gates[1].continuation.finish()
        await fulfillment(of: [nextRequest], timeout: 2)
        for gate in gates { gate.continuation.finish() }
        let values = await load.value
        let peak = await activity.peak
        XCTAssertEqual(values, inputs.map { $0 * 10 })
        XCTAssertEqual(peak, 3)
    }

    func testCancellationLeavesPendingRequestsUnstarted() async {
        let inputs = Array(0..<5)
        let gates = inputs.map { _ in AsyncStream<Void>.makeStream() }
        let running = expectation(description: "The first two requests started")
        running.expectedFulfillmentCount = 2
        let activity = Activity()

        let load = Task {
            await MusicRecommendationRequests.loadInOrder(inputs, limit: 2) { index in
                await activity.start(index)
                if index < 2 { running.fulfill() }
                for await _ in gates[index].stream { break }
                await activity.finish()
                return index
            }
        }
        await fulfillment(of: [running], timeout: 2)
        load.cancel()
        for gate in gates { gate.continuation.finish() }
        let values = await load.value
        let started = await activity.started
        XCTAssertTrue(values.isEmpty)
        XCTAssertEqual(started, [0, 1])
    }

    func testAStalledArtistDoesNotDiscardTheOtherArtistsSongs() async {
        let results = await MusicRecommendationRequests.loadInOrder([0, 1], limit: 2) { artist in
            try? await MusicRequestDeadline.run(after: .milliseconds(100)) {
                if artist == 0 { try await Task.sleep(for: .seconds(5)) }
                return "track-\(artist)"
            }
        }
        XCTAssertEqual(results, [nil, "track-1"])
    }

    private actor Activity {
        private var active = 0
        private(set) var peak = 0
        private(set) var started = Set<Int>()

        func start(_ index: Int) {
            started.insert(index)
            active += 1
            peak = max(active, peak)
        }

        func finish() { active -= 1 }
    }
}
