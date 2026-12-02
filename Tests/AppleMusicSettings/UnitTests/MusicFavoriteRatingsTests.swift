import Foundation
import XCTest

@MainActor
final class MusicFavoriteRatingsTests: XCTestCase {
    func testOverlappingViewsShareRequestsAndReuseUnfavoritedResults() async throws {
        let ratings = MusicFavoriteRatings()
        let endpoint = Endpoint()
        defer { endpoint.cancelPending() }
        let first = Task { try await ratings.favorites(in: ["101", "i.local"], fetch: endpoint.fetch) }
        try await endpoint.waitForCount(1)
        let second = Task { try await ratings.favorites(in: ["i.local", "102"], fetch: endpoint.fetch) }
        try await endpoint.waitForCount(2)
        XCTAssertEqual(endpoint.requested, [["101", "i.local"], ["102"]])
        try endpoint.reply(to: 1, with: ["102"])
        try endpoint.reply(to: 0, with: ["101"])
        let firstValue = try await first.value
        let secondValue = try await second.value
        XCTAssertEqual(firstValue, ["101"])
        XCTAssertEqual(secondValue, ["102"])

        let reopened = try await ratings.favorites(in: ["101", "102", "i.local"]) { _ in
            XCTFail("Both favorited and unfavorited songs should be cached")
            return []
        }
        XCTAssertEqual(reopened, ["101", "102"])
    }

    func testInvalidationRejectsLateResponsesFromPreviousLibraryState() async throws {
        let ratings = MusicFavoriteRatings()
        let endpoint = Endpoint()
        defer { endpoint.cancelPending() }
        let old = Task { try await ratings.favorites(in: ["101"], fetch: endpoint.fetch) }
        try await endpoint.waitForCount(1)
        ratings.invalidate()
        let new = Task { try await ratings.favorites(in: ["101"], fetch: endpoint.fetch) }
        try await endpoint.waitForCount(2)
        try endpoint.reply(to: 1, with: [])
        let current = try await new.value
        XCTAssertTrue(current.isEmpty)

        // MusicKit may finish after cancellation. Its old result must not replace the new answer.
        try endpoint.reply(to: 0, with: ["101"])
        do {
            _ = try await old.value
            XCTFail("The obsolete request should have been cancelled")
        } catch is CancellationError {}
        let reopened = try await ratings.favorites(in: ["101"]) { _ in
            XCTFail("Invalidated work must not clear the new cache")
            return ["101"]
        }
        XCTAssertTrue(reopened.isEmpty)
    }

    func testFailedFetchCanBeRetried() async throws {
        let ratings = MusicFavoriteRatings()
        do {
            _ = try await ratings.favorites(in: ["101"]) { _ in throw URLError(.notConnectedToInternet) }
            XCTFail("An unavailable response should be reported")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
        let favorites = try await ratings.favorites(in: ["101"]) { ids in
            XCTAssertEqual(ids, ["101"])
            return ["101"]
        }
        XCTAssertEqual(favorites, ["101"])
    }

    @MainActor
    private final class Endpoint {
        private(set) var requested: [Set<String>] = []
        private var pending: [Int: CheckedContinuation<Set<String>, Error>] = [:]

        func fetch(_ ids: Set<String>) async throws -> Set<String> {
            try await withCheckedThrowingContinuation { continuation in
                pending[requested.count] = continuation
                requested.append(ids)
            }
        }

        func waitForCount(_ count: Int) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(2))
            while requested.count < count && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(requested.count, count)
        }

        func reply(to index: Int, with favorites: Set<String>) throws {
            try XCTUnwrap(pending.removeValue(forKey: index)).resume(returning: favorites)
        }

        func cancelPending() {
            for continuation in pending.values { continuation.resume(throwing: CancellationError()) }
            pending.removeAll()
        }
    }
}
