import XCTest

@MainActor
final class MusicRecentAlbumRequestsTests: XCTestCase {
    func testRepeatedPlaysShareTheRunningRequestForEachSource() async {
        let requests = MusicRecentAlbumRequests()
        let catalog = MusicRecentAlbumRequests.Key(trackID: "123", isFromLibrary: false)
        let library = MusicRecentAlbumRequests.Key(trackID: "123", isFromLibrary: true)
        let catalogGate = AsyncStream<Void>.makeStream()
        let libraryGate = AsyncStream<Void>.makeStream()
        let started = expectation(description: "One lookup started for each source")
        started.expectedFulfillmentCount = 2
        let finished = expectation(description: "Both lookups finished")
        finished.expectedFulfillmentCount = 2
        var calls: [MusicRecentAlbumRequests.Key] = []

        for _ in 0..<12 {
            for (key, gate) in [(catalog, catalogGate), (library, libraryGate)] {
                requests.enqueue(key) {
                    calls.append(key)
                    started.fulfill()
                    for await _ in gate.stream { }
                    finished.fulfill()
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(Set(calls), [catalog, library])
        catalogGate.continuation.finish()
        libraryGate.continuation.finish()
        await fulfillment(of: [finished], timeout: 2)

        let retried = expectation(description: "An unresolved item can be retried after the lookup finishes")
        requests.enqueue(catalog) { retried.fulfill() }
        await fulfillment(of: [retried], timeout: 2)
    }

    func testPendingRequestsPreferTheLatestPlayAndDiscardItemsNoLongerInHistory() async {
        let requests = MusicRecentAlbumRequests()
        let runningGate = AsyncStream<Void>.makeStream()
        defer { runningGate.continuation.finish() }
        let otherGate = AsyncStream<Void>.makeStream()
        defer { otherGate.continuation.finish() }
        let running = expectation(description: "Both current requests are suspended")
        running.expectedFulfillmentCount = 2
        let drained = expectation(description: "The oldest retained lookup started")
        var calls: [String] = []

        for (id, gate) in [("first", runningGate), ("second", otherGate)] {
            requests.enqueue(.init(trackID: id, isFromLibrary: false)) {
                calls.append(id)
                running.fulfill()
                for await _ in gate.stream { }
            }
        }
        let oldest = MusicRecentAlbumRequests.Key(trackID: "oldest", isFromLibrary: true)
        let replayed = MusicRecentAlbumRequests.Key(trackID: "replayed", isFromLibrary: true)
        let newest = MusicRecentAlbumRequests.Key(trackID: "newest", isFromLibrary: false)

        requests.enqueue(oldest) {
            calls.append(oldest.trackID)
            drained.fulfill()
        }
        for index in 0..<20 {
            requests.enqueue(.init(trackID: "discarded-\(index)", isFromLibrary: false)) {
                XCTFail("A discarded history item started a lookup")
            }
        }
        requests.enqueue(replayed) { XCTFail("The pending lookup should use the latest play") }
        requests.enqueue(newest) { calls.append(newest.trackID) }
        requests.enqueue(replayed) { calls.append(replayed.trackID) }
        let retained = Set([oldest, replayed, newest])
        requests.discardPending { !retained.contains($0) }

        await fulfillment(of: [running], timeout: 2)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(Set(calls), ["first", "second"])
        runningGate.continuation.finish()
        await fulfillment(of: [drained], timeout: 2)
        XCTAssertEqual(Array(calls.dropFirst(2)), ["replayed", "newest", "oldest"])
    }
}
