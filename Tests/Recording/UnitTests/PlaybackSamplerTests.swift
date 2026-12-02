import SoundWalkCore
import XCTest

@MainActor
final class PlaybackSamplerTests: XCTestCase {
    func testRapidRefreshesReadOnceWithoutReplacingTheSource() async {
        let source = Source(interval: 30)
        let sampler = PlaybackSampler()
        defer { sampler.stop() }
        let initial = expectation(description: "Initial snapshot")
        let refreshed = expectation(description: "One refresh")
        refreshed.assertForOverFulfill = true
        let snapshotAfterRefresh = expectation(description: "No redundant sample")
        snapshotAfterRefresh.isInverted = true
        sampler.start(source: source) { _ in
            switch source.reads {
            case 1: initial.fulfill()
            case 2: refreshed.fulfill()
            default: snapshotAfterRefresh.fulfill()
            }
        }
        await fulfillment(of: [initial], timeout: 2)
        for _ in 0..<12 { sampler.refresh(after: .milliseconds(50)) }
        await fulfillment(of: [refreshed], timeout: 2)
        await fulfillment(of: [snapshotAfterRefresh], timeout: 0.2)
        XCTAssertEqual(source.reads, 2)
    }

    func testDeferredRefreshDoesNotPostponePeriodicSnapshot() async {
        let sampler = PlaybackSampler()
        let source = Source(interval: 0.1)
        defer { sampler.stop() }
        let initial = expectation(description: "Initial snapshot")
        let periodic = expectation(description: "Second regular snapshot")
        sampler.start(source: source) { _ in
            if source.reads == 1 { initial.fulfill() }
            if source.reads == 2 { periodic.fulfill() }
        }
        await fulfillment(of: [initial], timeout: 2)
        sampler.refresh(after: .seconds(5))
        await fulfillment(of: [periodic], timeout: 1)
    }

    func testStoppingOrReplacingTheSourceDiscardsItsPendingRefresh() async {
        let sampler = PlaybackSampler()
        let original = Source(interval: 30)
        let replacement = Source(interval: 30)
        defer { sampler.stop() }
        let initial = expectation(description: "Original source")
        let replaced = expectation(description: "Replacement source")
        let originalReadAgain = expectation(description: "Old refresh must not fire")
        originalReadAgain.isInverted = true
        sampler.start(source: original) { _ in
            if original.reads == 1 { initial.fulfill() }
            else { originalReadAgain.fulfill() }
        }
        await fulfillment(of: [initial], timeout: 2)
        sampler.refresh(after: .milliseconds(50))
        sampler.stop()
        sampler.refresh()
        sampler.start(source: replacement) { _ in replaced.fulfill() }
        await fulfillment(of: [replaced], timeout: 2)
        await fulfillment(of: [originalReadAgain], timeout: 0.2)
        XCTAssertEqual(original.reads, 1)
        XCTAssertEqual(replacement.reads, 1)
    }

    @MainActor
    private final class Source: MusicSource {
        nonisolated let interval: TimeInterval
        private(set) var reads = 0

        init(interval: TimeInterval) { self.interval = interval }

        func snapshot() -> PlaybackSnapshot {
            reads += 1
            return PlaybackSnapshot(observedAt: .now, content: nil)
        }
    }
}
