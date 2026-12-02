import XCTest

@MainActor
final class MusicRecommendationSeedCacheTests: XCTestCase {
    func testSuccessIsSharedEvenWhenTheFirstWaiterIsCancelled() async {
        let cache = MusicRecommendationSeedCache<Int>(freshFor: .seconds(600))
        let gate = AsyncStream<Void>.makeStream()
        let started = expectation(description: "The shared load started")
        let first = Task {
            await cache.value {
                started.fulfill()
                for await _ in gate.stream { }
                return (1, true)
            }
        }
        await fulfillment(of: [started], timeout: 2)
        first.cancel()
        let joined = expectation(description: "A second request joined the load")
        let second = Task {
            joined.fulfill()
            return await cache.value {
                XCTFail("The newer request should share the existing load")
                return (2, true)
            }
        }
        await fulfillment(of: [joined], timeout: 2)
        gate.continuation.finish()
        let abandoned = await first.value
        let result = await second.value
        let reused = await cache.value {
            XCTFail("The completed sources should be reused")
            return (3, true)
        }
        XCTAssertNil(abandoned)
        XCTAssertEqual(result, 1)
        XCTAssertEqual(reused, 1)
    }

    func testPartialSourcesAreTemporaryAndExpiredSourcesAreReloaded() async {
        var now = ContinuousClock.now
        let cache = MusicRecommendationSeedCache<Int>(freshFor: .seconds(10), now: { now })
        let partial = await cache.value { (1, false) }
        let loaded = await cache.value { (2, true) }
        now = now.advanced(by: .seconds(9))
        let reused = await cache.value { (3, true) }
        now = now.advanced(by: .seconds(1))
        let refreshed = await cache.value { (4, true) }
        XCTAssertEqual([partial, loaded, reused, refreshed], [1, 2, 2, 4])
    }

    func testDefaultLifetimeCoversTheNextRefillDuringContinuousPlayback() async {
        var now = ContinuousClock.now
        let cache = MusicRecommendationSeedCache<Int>(now: { now })
        let first = await cache.value { (1, true) }
        now = now.advanced(by: .seconds(30 * 60))
        let nextRefill = await cache.value { (2, true) }
        now = now.advanced(by: .seconds(30 * 60))
        let refreshed = await cache.value { (3, true) }
        XCTAssertEqual([first, nextRefill, refreshed], [1, 1, 3])
    }

    func testResetRejectsLateResultsAndKeepsTheNewSessionsSources() async {
        let cache = MusicRecommendationSeedCache<Int>(freshFor: .seconds(600))
        let started = expectation(description: "The old session is loading")
        var reply: CheckedContinuation<Void, Never>?
        let old = Task {
            await cache.value {
                await withCheckedContinuation { continuation in
                    reply = continuation
                    started.fulfill()
                }
                return (1, true)
            }
        }
        await fulfillment(of: [started], timeout: 2)
        cache.reset()
        let current = await cache.value { (2, true) }
        reply?.resume()
        let discarded = await old.value
        let retained = await cache.value { (3, true) }
        XCTAssertEqual(current, 2)
        XCTAssertNil(discarded)
        XCTAssertEqual(retained, 2)
    }

    func testCancellingOutOfRangeLoadPreservesValidCachedSources() async {
        let cache = MusicRecommendationSeedCache<Int>()
        let preserved = await cache.value { (1, true) }
        cache.cancelPending()
        let reused = await cache.value { (2, true) }
        XCTAssertEqual(preserved, 1)
        XCTAssertEqual(reused, 1)

        cache.reset()
        let available = expectation(description: "Load started")
        let gate = AsyncStream<Void>.makeStream()
        let old = Task {
            await cache.value {
                available.fulfill()
                for await _ in gate.stream { break }
                XCTAssertTrue(Task.isCancelled)
                return (3, true)
            }
        }
        await fulfillment(of: [available], timeout: 2)
        cache.cancelPending()
        gate.continuation.finish()
        let discarded = await old.value
        let reloaded = await cache.value { (4, true) }
        XCTAssertNil(discarded)
        XCTAssertEqual(reloaded, 4)
    }
}
