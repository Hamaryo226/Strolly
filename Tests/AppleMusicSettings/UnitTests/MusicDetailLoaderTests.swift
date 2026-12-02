import XCTest

@MainActor
final class MusicDetailLoaderTests: XCTestCase {
    func testReopenReusesTheResultAndEvictionHonorsItemBudget() async throws {
        let loader = MusicDetailLoader<String, [Int]>(countLimit: 4, costLimit: 5, freshFor: .seconds(60), cost: \.count)
        _ = try await loader.value(for: "first") { [1, 2, 3] }
        _ = try await loader.value(for: "second") { [4, 5] }

        let reopened = try await loader.value(for: "first") {
            XCTFail("Returning to a recently opened detail should use its cached value")
            return []
        }
        XCTAssertEqual(reopened, [1, 2, 3])
        _ = try await loader.value(for: "third") { [6, 7] }

        XCTAssertEqual(loader.cachedValue(for: "first"), [1, 2, 3])
        XCTAssertNil(loader.cachedValue(for: "second"))
        XCTAssertEqual(loader.cachedValue(for: "third"), [6, 7])
    }

    func testExpiredResultCanBeRefreshed() async throws {
        let loader = MusicDetailLoader<String, Int>(countLimit: 2, costLimit: 2, freshFor: .zero) { _ in 1 }
        let first = try await loader.value(for: "artist") { 1 }
        XCTAssertEqual(first, 1)
        XCTAssertNil(loader.cachedValue(for: "artist"))
        let updated = try await loader.value(for: "artist") { 2 }
        XCTAssertEqual(updated, 2)
    }

    func testFailedArtistDoesNotInvalidateRelatedAlbumAndCanBeRetried() async throws {
        struct LoadFailed: Error {}
        let albums = MusicDetailLoader<String, Int>(countLimit: 4, costLimit: 4, freshFor: .seconds(60)) { _ in 1 }
        let artists = MusicDetailLoader<String, Int>(countLimit: 4, costLimit: 4, freshFor: .seconds(60)) { _ in 1 }
        _ = try await albums.value(for: "album-one") { 10 }
        do {
            _ = try await artists.value(for: "artist") { throw LoadFailed() }
            XCTFail("The failed lookup should be retriable")
        } catch is LoadFailed {}

        XCTAssertNil(artists.cachedValue(for: "artist"))
        let related = try await albums.value(for: "album-one") {
            XCTFail("The successful album data should stay cached")
            return -1
        }
        XCTAssertEqual(related, 10)
        let works = try await artists.value(for: "artist") { 20 }
        _ = try await albums.value(for: "album-two") { 11 }
        let reused = try await artists.value(for: "artist") {
            XCTFail("Another album by the same artist should reuse the result")
            return -1
        }
        XCTAssertEqual(works, reused)
    }

    func testStaleValueRemainsAvailableDuringAFailedRefreshWhenRequested() async throws {
        struct LoadFailed: Error {}
        let loader = MusicDetailLoader<String, [Int]>(countLimit: 8, costLimit: 720, freshFor: .zero,
                                                     keepsExpiredValues: true, cost: \.count)
        _ = try await loader.value(for: "genre") { [1, 2, 3] }
        do {
            _ = try await loader.value(for: "genre") { throw LoadFailed() }
            XCTFail("An expired entry should be refreshed")
        } catch is LoadFailed {}
        XCTAssertNil(loader.cachedValue(for: "genre"))
        XCTAssertEqual(loader.cachedValue(for: "genre", includingExpired: true), [1, 2, 3])
    }

    func testDiscardingCacheCompletesAnActiveLoadWithoutRetainingItsResult() async throws {
        let loader = MusicDetailLoader<String, Int>(countLimit: 2, costLimit: 2, freshFor: .seconds(60)) { _ in 1 }
        _ = try await loader.value(for: "earlier") { 20 }
        let started = expectation(description: "Started loading the visible page")
        let reply = AsyncStream<Int>.makeStream()
        defer { reply.continuation.finish() }
        let active = Task {
            try await loader.value(for: "visible") {
                started.fulfill()
                for await value in reply.stream { return value }
                throw CancellationError()
            }
        }
        await fulfillment(of: [started], timeout: 2)
        loader.discardCachedValues()
        XCTAssertNil(loader.cachedValue(for: "earlier"))
        reply.continuation.yield(42)
        let displayed = try await active.value
        XCTAssertEqual(displayed, 42)
        XCTAssertNil(loader.cachedValue(for: "visible"))

        let reopened = try await loader.value(for: "visible") { 43 }
        XCTAssertEqual(reopened, 43)
        XCTAssertEqual(loader.cachedValue(for: "visible"), 43)
    }
}
