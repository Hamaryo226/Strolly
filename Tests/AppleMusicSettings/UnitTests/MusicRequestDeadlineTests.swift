import XCTest

@MainActor
final class MusicRequestDeadlineTests: XCTestCase {
    func testDeadlineReturnsWhileTheRequestIsStillSuspended() async {
        let request = StalledRequest()
        let release = Task {
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            request.release()
        }
        defer {
            release.cancel()
            request.release()
        }
        do {
            let _ = try await request.run(deadline: .milliseconds(40))
            XCTFail("Expected deadline")
        } catch is MusicRequestDeadline.Expired {
            XCTAssertTrue(request.isWaiting)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellingCallerDoesNotWaitForTheRequest() async {
        let request = StalledRequest()
        let release = Task {
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            request.release()
        }
        defer {
            release.cancel()
            request.release()
        }
        let task = Task { try await request.run(deadline: .seconds(3)) }
        await request.waitUntilStarted()
        task.cancel()
        let result = await task.result
        XCTAssertTrue(request.isWaiting)
        guard case .failure(is CancellationError) = result else {
            return XCTFail("Expected caller cancellation")
        }
    }

    @MainActor
    private final class StalledRequest {
        private var response: CheckedContinuation<Int, Never>?
        private var started: CheckedContinuation<Void, Never>?
        var isWaiting: Bool { response != nil }

        func run(deadline: Duration) async throws -> Int {
            try await MusicRequestDeadline.run(after: deadline) {
                await withCheckedContinuation {
                    self.response = $0
                    self.started?.resume()
                    self.started = nil
                }
            }
        }

        func waitUntilStarted() async {
            if !isWaiting { await withCheckedContinuation { started = $0 } }
        }

        func release() {
            response?.resume(returning: 42)
            response = nil
        }
    }
}
