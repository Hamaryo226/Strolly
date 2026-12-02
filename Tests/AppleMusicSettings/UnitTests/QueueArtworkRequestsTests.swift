import Foundation
import SoundWalkCore
import XCTest

@MainActor
final class QueueArtworkRequestsTests: XCTestCase {
    func testCancellingTheLastListenerFreesTheQueueAndDiscardsTheOldReply() async {
        let loader = ControlledLoader()
        let requests = QueueArtworkRequests(load: loader.load)
        let track = makeTrack("song")
        let first = Task { await requests.artwork(for: track) }
        defer {
            first.cancel()
            loader.releaseRemaining()
        }
        guard await waitFor({ loader.requests.count == 1 }) else { return XCTFail("No first request") }
        first.cancel()
        let cancelled = await first.value
        XCTAssertNil(cancelled)

        let replacement = Task { await requests.artwork(for: track) }
        defer { replacement.cancel() }
        guard await waitFor({ loader.requests.count == 2 }) else {
            return XCTFail("The old request blocked the replacement")
        }
        loader.reply(0, with: URL(string: "https://example.invalid/old")!)
        let didCancelOldRequest = await waitFor { loader.cancelled.contains(0) }
        XCTAssertTrue(didCancelOldRequest)
        let newURL = URL(string: "https://example.invalid/new")!
        loader.reply(1, with: newURL)
        let actual = await replacement.value
        XCTAssertEqual(actual, newURL)
        XCTAssertEqual(loader.requests, [["song"], ["song"]])
        XCTAssertTrue(loader.cancelled.contains(0))
    }

    func testCancellingOneListenerLeavesTheSharedRequestRunning() async {
        let loader = ControlledLoader()
        let requests = QueueArtworkRequests(load: loader.load)
        let track = makeTrack("shared")
        let first = Task { await requests.artwork(for: track) }
        let second = Task { await requests.artwork(for: track) }
        defer {
            first.cancel()
            second.cancel()
            loader.releaseRemaining()
        }
        guard await waitFor({ loader.requests.count == 1 }) else { return XCTFail("No shared request") }
        first.cancel()
        let cancelled = await first.value
        XCTAssertNil(cancelled)

        let url = URL(string: "https://example.invalid/shared")!
        loader.reply(0, with: url)
        loader.replyToFutureRequests(with: url)
        let actual = await second.value
        XCTAssertEqual(actual, url)
        XCTAssertEqual(loader.requests, [["shared"]])
        XCTAssertFalse(loader.cancelled.contains(0))
    }

    private func makeTrack(_ id: String) -> TrackInfo {
        TrackInfo(id: id, title: id, artist: "Test", durationMs: 180_000)
    }

    private func waitFor(_ predicate: () -> Bool) async -> Bool {
        let limit = ContinuousClock.now + .seconds(2)
        while !predicate(), ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        return predicate()
    }

    @MainActor
    private final class ControlledLoader {
        private(set) var requests: [[String]] = []
        private(set) var cancelled: Set<Int> = []
        private var replies: [Int: CheckedContinuation<URL?, Never>] = [:]
        private var defaultURL: URL?
        private var repliesImmediately = false

        func load(_ tracks: [TrackInfo]) async -> [String: URL] {
            let index = requests.count
            let ids = tracks.map(\.id)
            requests.append(ids)
            let url = if repliesImmediately {
                defaultURL
            } else {
                await withCheckedContinuation { replies[index] = $0 }
            }
            if Task.isCancelled { cancelled.insert(index) }
            guard let url else { return [:] }
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, url) })
        }

        func reply(_ index: Int, with url: URL) {
            replies.removeValue(forKey: index)?.resume(returning: url)
        }

        func replyToFutureRequests(with url: URL) {
            defaultURL = url
            repliesImmediately = true
        }

        func releaseRemaining() {
            repliesImmediately = true
            for response in replies.values { response.resume(returning: nil) }
            replies.removeAll()
        }
    }
}
