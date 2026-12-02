import XCTest

@MainActor
final class MusicSearchDebounceTests: XCTestCase {
    func testSubmitReleasesTheCurrentDelay() async throws {
        let debounce = MusicSearchDebounce()
        let started = expectation(description: "Entered the debounce")
        let finished = expectation(description: "Submission released the debounce")
        let search = Task {
            started.fulfill()
            try await debounce.wait(for: .seconds(10))
            finished.fulfill()
        }
        defer { search.cancel() }
        await fulfillment(of: [started], timeout: 2)
        debounce.submit()
        await fulfillment(of: [finished], timeout: 2)
    }

    func testCancellingTheSearchDoesNotReleaseItAsASubmission() async {
        let debounce = MusicSearchDebounce()
        let started = expectation(description: "Entered the debounce")
        let search = Task {
            started.fulfill()
            try await debounce.wait(for: .seconds(10))
        }
        await fulfillment(of: [started], timeout: 2)
        search.cancel()
        do {
            try await search.value
            XCTFail("A cancelled search must not start the request")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
