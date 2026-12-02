import XCTest
import UIKit

final class ArtworkTests: XCTestCase {
    func testCDNDimensionsPreserveFormatAspectAndQuery() {
        let source = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/cover/3000x1500bb-60.png?x=one#image")!
        let sized = ArtworkCache.sized(source, pixels: 800)
        XCTAssertEqual(sized.path, "/image/thumb/cover/800x400bb-60.png")
        XCTAssertEqual(sized.query, "x=one")
        XCTAssertEqual(sized.fragment, "image")
        let opaque = URL(string: "https://images.example.com/3000x3000.jpg")!
        XCTAssertEqual(ArtworkCache.sized(opaque, pixels: 96), opaque)
        let lookalike = URL(string: "https://notmzstatic.com/3000x3000.jpg")!
        XCTAssertEqual(ArtworkCache.sized(lookalike, pixels: 96), lookalike)
    }

    func testScreenScaleAndFillDemand() {
        XCTAssertEqual(ArtworkCache.bucket(forPoints: 20, scale: 3), 64)
        XCTAssertEqual(ArtworkCache.bucket(forPoints: 52, scale: 3), 160)
        XCTAssertEqual(ArtworkCache.bucket(forPoints: 80, scale: 2), 160)
        XCTAssertEqual(ArtworkCache.bucket(forPoints: 560, scale: 3), 2048)
        XCTAssertEqual(ArtworkCache.bucket(forPoints: .infinity), 2048)
        XCTAssertEqual(ArtworkCache.bucket(forPoints: .nan), 64)
        let wide = URL(string: "https://is1-ssl.mzstatic.com/a/3000x1500bb.jpg")!
        XCTAssertEqual(ArtworkCache.pixels(for: wide, width: 100, height: 100, scale: 2), 540)
        XCTAssertEqual(ArtworkCache.pixels(for: wide, width: 100, height: 100, scale: 2, fills: false), 240)
    }

    func testSizingMemoKeepsURLQueryAndIndependentPixelSizes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(side: 240))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder)
        let url = URL(string: "https://is1-ssl.mzstatic.com/art/600x600bb.png?v=1")!
        let changedURL = URL(string: "https://is1-ssl.mzstatic.com/art/600x600bb.png?v=2")!
        for (source, pixels) in [(url, 96), (url, 160), (changedURL, 96)] {
            let image = await cache.image(source, pixels: pixels)
            XCTAssertEqual(image?.cgImage?.width, pixels)
            XCTAssertTrue(image === cache.cached(source, pixels: pixels))
        }
        XCTAssertEqual(MockArtworkProtocol.urls.map(\.lastPathComponent), ["96x96bb.png", "160x160bb.png", "96x96bb.png"])
        XCTAssertEqual(MockArtworkProtocol.urls.compactMap(\.query), ["v=1", "v=1", "v=2"])

        let uppercase = URL(string: "https://is1-ssl.mzstatic.com/art/600X300bb.PNG")!
        XCTAssertEqual(ArtworkCache.sized(uppercase, pixels: 160).lastPathComponent, "160x80bb.PNG")
        XCTAssertEqual(ArtworkCache.pixels(for: uppercase, width: 80, height: 80, scale: 2), 360)
    }

    func testDecodeIsBoundedBeforeRendering() throws {
        let image = try XCTUnwrap(ArtworkCache.downsample(Self.sourcePNG(), pixels: 96))
        let cg = try XCTUnwrap(image.cgImage)
        XCTAssertLessThanOrEqual(max(cg.width, cg.height), 96)
        XCTAssertLessThanOrEqual(cg.bytesPerRow * cg.height, 96 * 96 * 4)
    }

    func testConcurrentEquivalentURLsShareOneRequestAndDiskPreservesAlpha() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let session = URLSession(configuration: config)
        let cache = ArtworkCache(session: session, directory: folder)
        let urls = [URL(string: "https://is1-ssl.mzstatic.com/a/600x600bb.png")!,
                    URL(string: "https://is1-ssl.mzstatic.com/a/1200x1200bb.png")!]
        let count = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<20 { group.addTask { await cache.image(urls[i % 2], pixels: 160) != nil } }
            var count = 0
            for await success in group { if success { count += 1 } }
            return count
        }
        XCTAssertEqual(count, 20)
        XCTAssertEqual(MockArtworkProtocol.urls.count, 1)
        XCTAssertEqual(MockArtworkProtocol.urls.first?.lastPathComponent, "160x160bb.png")
        // A new instance has no memory cache and must read the processed disk image.
        try await waitForDisk { !self.thumbnailFiles(in: folder).isEmpty }
        let fresh = ArtworkCache(session: session, directory: folder)
        let restored = await fresh.image(urls[1], pixels: 160)
        let cg = try XCTUnwrap(restored?.cgImage)
        XCTAssertLessThanOrEqual(cg.width, 160)
        XCTAssertTrue([CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(cg.alphaInfo))
        XCTAssertEqual(MockArtworkProtocol.urls.count, 1)
    }

    func testCancelledSubscriberReturnsPromptlyWithoutCancellingSharedRequest() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(), delay: 2)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder)
        let url = URL(string: "https://is1-ssl.mzstatic.com/a/1200x1200bb.png")!
        let first = Task { await cache.image(url, pixels: 160) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls.count, 1)
        let second = Task { await cache.image(url, pixels: 160) }
        first.cancel()
        let cancelled = expectation(description: "Cancelled subscriber stops waiting before the response")
        Task {
            let image = await first.value
            XCTAssertNil(image)
            cancelled.fulfill()
        }
        await fulfillment(of: [cancelled], timeout: 1)
        let image = await second.value
        XCTAssertNotNil(image)
        XCTAssertEqual(MockArtworkProtocol.urls.count, 1)
    }

    func testNewSubscriberReusesLoadAfterAllPriorSubscribersCancel() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(), delay: 1)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder)
        let url = URL(string: "https://is1-ssl.mzstatic.com/a/1200x1200bb.png")!
        let first = Task { await cache.image(url, pixels: 160) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls.count, 1)
        first.cancel()
        let cancelled = await first.value
        XCTAssertNil(cancelled)
        let restored = await cache.image(url, pixels: 160)
        XCTAssertNotNil(restored)
        XCTAssertEqual(MockArtworkProtocol.urls.count, 1)
    }

    func testLeavingAnArtworkStopsItsDownloadEvenWithoutQueuedWork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = URL(string: "https://images.example.com/abandoned.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96), firstDelay: 4)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, diskByteLimit: 0)
        let old = Task { await cache.image(url, pixels: 96) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls, [url])
        let start = ContinuousClock.now
        old.cancel()
        let abandoned = await old.value
        XCTAssertNil(abandoned)

        for _ in 0..<120 where MockArtworkProtocol.stoppedURLs.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        print("ARTWORK_UNUSED_REQUESTS_STOPPED \(MockArtworkProtocol.stoppedURLs.count) after \(start.duration(to: .now))")
        XCTAssertEqual(MockArtworkProtocol.stoppedURLs, [url])
        guard MockArtworkProtocol.stoppedURLs == [url] else { return }
        XCTAssertNil(cache.cached(url, pixels: 96))
        let returned = await cache.image(url, pixels: 96)
        XCTAssertNotNil(returned)
        XCTAssertEqual(MockArtworkProtocol.urls, [url, url])
    }

    func testSeveralUnusedDownloadsStopWhileOtherSizesKeepSharingAnActiveDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = URL(string: "https://images.example.com/first-offscreen.png")!
        let second = URL(string: "https://images.example.com/second-offscreen.png")!
        let shared = URL(string: "https://images.example.com/shared.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 240), delays: [first: 4, second: 4, shared: 0.9])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder,
                                 diskByteLimit: 0, maxConcurrentLoads: 4)
        let firstOffscreen = Task { await cache.image(first, pixels: 96) }
        let secondOffscreen = Task { await cache.image(second, pixels: 96) }
        let visibleSize = Task { await cache.image(shared, pixels: 240) }
        let offscreenSize = Task { await cache.image(shared, pixels: 96) }
        for _ in 0..<100 where Set(MockArtworkProtocol.urls).count < 3 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(Set(MockArtworkProtocol.urls), [first, second, shared])
        firstOffscreen.cancel()
        secondOffscreen.cancel()
        offscreenSize.cancel()
        let abandoned = await (firstOffscreen.value, secondOffscreen.value, offscreenSize.value)
        XCTAssertNil(abandoned.0)
        XCTAssertNil(abandoned.1)
        XCTAssertNil(abandoned.2)

        for _ in 0..<120 where MockArtworkProtocol.stoppedURLs.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(Set(MockArtworkProtocol.stoppedURLs), [first, second])
        let visible = await visibleSize.value
        XCTAssertEqual(visible?.cgImage?.width, 240)
        XCTAssertEqual(MockArtworkProtocol.urls.filter { $0 == shared }.count, 1)
    }

    func testTwoSizesOfTheSameSourceShareTheDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(), delay: 0.3)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder)
        let url = URL(string: "https://images.example.com/cover.png")!
        async let small = cache.image(url, pixels: 96)
        async let large = cache.image(url, pixels: 240)
        let images = await (small, large)
        XCTAssertEqual(images.0?.cgImage?.width, 96)
        XCTAssertEqual(images.1?.cgImage?.width, 240)
        XCTAssertEqual(MockArtworkProtocol.urls, [url])
    }

    func testQueuedSizesReuseTheSourceAfterTheDownloadFinishes() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = URL(string: "https://images.example.com/shared.png")!
        let other = URL(string: "https://images.example.com/other.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 360), delays: [shared: 0.6])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 1)
        let first = Task { await cache.image(shared, pixels: 96) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls, [shared])
        async let second = cache.image(shared, pixels: 160)
        async let third = cache.image(shared, pixels: 240)
        async let unrelated = cache.image(other, pixels: 96)
        let (small, medium, large, independent) = await (first.value, second, third, unrelated)
        XCTAssertEqual(small?.cgImage?.width, 96)
        XCTAssertEqual(medium?.cgImage?.width, 160)
        XCTAssertEqual(large?.cgImage?.width, 240)
        XCTAssertNotNil(independent)
        XCTAssertEqual(MockArtworkProtocol.urls, [shared, other])
        XCTAssertEqual(MockArtworkProtocol.peakActiveRequests, 1)
        let later = await cache.image(shared, pixels: 360)
        XCTAssertEqual(later?.cgImage?.width, 360)
        XCTAssertEqual(MockArtworkProtocol.urls, [shared, other, shared])
    }

    func testQueuedSizeRetriesAfterInvalidSourceData() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = URL(string: "https://images.example.com/retry.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 240), delay: 0.4, firstResponse: Data([0, 1, 2]))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 1)
        let first = Task { await cache.image(url, pixels: 96) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls, [url])
        let recovered = await cache.image(url, pixels: 160)
        let failed = await first.value
        XCTAssertNil(failed)
        XCTAssertEqual(recovered?.cgImage?.width, 160)
        XCTAssertEqual(MockArtworkProtocol.urls, [url, url])
    }

    func testWaitingArtworkCanReplaceAbandonedNetworkWork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let obsolete = URL(string: "https://images.example.com/offscreen.png")!
        let visible = URL(string: "https://images.example.com/visible.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96), delays: [obsolete: 2.5])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 1)
        let old = Task { await cache.image(obsolete, pixels: 96) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls, [obsolete])
        let next = Task { await cache.image(visible, pixels: 96) }
        old.cancel()
        let done = expectation(description: "Visible artwork uses the slot without waiting for the abandoned response")
        let start = ContinuousClock.now
        let check = Task {
            let image = await next.value
            XCTAssertNotNil(image)
            print("ARTWORK_VISIBLE_WAIT \(start.duration(to: .now))")
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 1.2)
        await check.value
        let abandoned = await old.value
        XCTAssertNil(abandoned)
        XCTAssertEqual(MockArtworkProtocol.urls, [obsolete, visible])
        XCTAssertEqual(MockArtworkProtocol.peakActiveRequests, 1)
    }

    func testWaitingArtworkSkipsAbandonedLocalDecodeAndCanReloadItLater() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let obsolete = folder.appendingPathComponent("offscreen.png")
        let visible = folder.appendingPathComponent("visible.png")
        let source = Self.sourcePNG(side: 240)
        try source.write(to: obsolete)
        try source.write(to: visible)

        let cacheReadStarted = expectation(description: "The first request holds the only load slot")
        cacheReadStarted.assertForOverFulfill = false
        let allowCacheRead = DispatchSemaphore(value: 0)
        let thumbnails = folder.appendingPathComponent("thumbnails", isDirectory: true)
        let cache = ArtworkCache(directory: thumbnails, diskByteLimit: 0, maxConcurrentLoads: 1, readCachedFile: { _ in
            cacheReadStarted.fulfill()
            _ = allowCacheRead.wait(timeout: .now() + 2)
            return nil
        })
        let old = Task { await cache.image(obsolete, pixels: 160) }
        await fulfillment(of: [cacheReadStarted], timeout: 2)
        old.cancel()
        let next: Task<UIImage?, Never>
        if #available(iOS 26, *) {
            // Run until the visible request suspends in the queue.
            next = Task.immediateDetached { await cache.image(visible, pixels: 96) }
        } else {
            next = Task { await cache.image(visible, pixels: 96) }
            try await Task.sleep(for: .milliseconds(100))
        }
        DispatchQueue.global(qos: .userInitiated).async {
            allowCacheRead.signal()
            allowCacheRead.signal()
        }

        let (oldImage, visibleImage) = await (old.value, next.value)
        XCTAssertNil(oldImage)
        XCTAssertEqual(visibleImage?.cgImage?.width, 96)
        XCTAssertNil(cache.cached(obsolete, pixels: 160))
        allowCacheRead.signal()
        let reloaded = await cache.image(obsolete, pixels: 160)
        XCTAssertEqual(reloaded?.cgImage?.width, 160)
    }

    func testWaitingArtworkDoesNotCancelDownloadUsedByAnotherSize() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = URL(string: "https://images.example.com/shared.png")!
        let visible = URL(string: "https://images.example.com/visible.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 240), delays: [shared: 0.7])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 2)
        let first = Task { await cache.image(shared, pixels: 96) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let large = Task { await cache.image(shared, pixels: 240) }
        try await Task.sleep(for: .milliseconds(100))
        let next = Task { await cache.image(visible, pixels: 96) }
        first.cancel()
        let (small, big, following) = await (first.value, large.value, next.value)
        XCTAssertNil(small)
        XCTAssertEqual(big?.cgImage?.width, 240)
        XCTAssertEqual(following?.cgImage?.width, 96)
        XCTAssertEqual(MockArtworkProtocol.urls, [shared, visible])
    }

    func testAbandonedSizeReleasesSlotWhileTheSharedDownloadContinues() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = URL(string: "https://images.example.com/shared.png")!
        let visible = URL(string: "https://images.example.com/next.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 240), delays: [shared: 2.5])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, diskByteLimit: 0,
                                 maxConcurrentLoads: 2)
        let old = Task { await cache.image(shared, pixels: 96) }
        try await waitForDisk { MockArtworkProtocol.urls == [shared] }
        let retained = Task { await cache.image(shared, pixels: 240) }
        try await Task.sleep(for: .milliseconds(100))

        let shown = expectation(description: "The visible image loads while the shared transfer continues")
        let start = ContinuousClock.now
        let next = Task {
            let image = await cache.image(visible, pixels: 96)
            print("ARTWORK_SHARED_SLOT_WAIT \(start.duration(to: .now))")
            XCTAssertEqual(image?.cgImage?.width, 96)
            shown.fulfill()
        }
        old.cancel()
        await fulfillment(of: [shown], timeout: 1.3)
        await next.value

        let cancelled = await old.value
        let larger = await retained.value
        XCTAssertNil(cancelled)
        XCTAssertNil(cache.cached(shared, pixels: 96))
        XCTAssertEqual(larger?.cgImage?.width, 240)
        XCTAssertEqual(MockArtworkProtocol.urls, [shared, visible])
        XCTAssertLessThanOrEqual(MockArtworkProtocol.peakActiveRequests, 2)
    }

    func testArtworkBurstKeepsTheActiveLoadCountBounded() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96), delay: 0.15)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 3)
        let count = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<12 {
                let url = URL(string: "https://artwork-\(index).example.com/cover.png")!
                group.addTask { await cache.image(url, pixels: 96) != nil }
            }
            var count = 0
            for await success in group where success { count += 1 }
            return count
        }
        XCTAssertEqual(count, 12)
        XCTAssertEqual(MockArtworkProtocol.urls.count, 12)
        XCTAssertEqual(MockArtworkProtocol.peakActiveRequests, 3)
    }

    func testCancelledQueuedArtworkIsSkippedAndCanBeRequestedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96), delay: 0.5)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 1)
        let firstURL = URL(string: "https://images.example.com/first.png")!
        let abandonedURL = URL(string: "https://images.example.com/abandoned.png")!
        let nextURL = URL(string: "https://images.example.com/next.png")!
        let first = Task { await cache.image(firstURL, pixels: 96) }
        for _ in 0..<100 where MockArtworkProtocol.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(MockArtworkProtocol.urls, [firstURL])
        let abandoned = Task { await cache.image(abandonedURL, pixels: 96) }
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(MockArtworkProtocol.urls, [firstURL])
        abandoned.cancel()
        let cancelled = await abandoned.value
        XCTAssertNil(cancelled)
        let next = await cache.image(nextURL, pixels: 96)
        let firstImage = await first.value
        XCTAssertNotNil(next)
        XCTAssertNotNil(firstImage)
        XCTAssertEqual(MockArtworkProtocol.urls, [firstURL, nextURL])
        let reopened = await cache.image(abandonedURL, pixels: 96)
        XCTAssertNotNil(reopened)
        XCTAssertEqual(MockArtworkProtocol.urls, [firstURL, nextURL, abandonedURL])
    }

    func testMixedSizesKeepTheirArrivalOrderAfterQueuedCancellation() async throws {
        let start = URL(string: "https://images.example.com/loading.png")!
        let large = URL(string: "https://images.example.com/large-first.png")!
        let cancelled = URL(string: "https://images.example.com/cancelled.png")!
        let thumbnail = URL(string: "https://images.example.com/thumbnail.png")!
        let last = URL(string: "https://images.example.com/large-last.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96), delays: [start: 0.9])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), diskByteLimit: 0, maxConcurrentLoads: 1)

        let active = Task { await cache.image(start, pixels: 96) }
        try await waitForDisk { MockArtworkProtocol.urls == [start] }
        let bigFirst = Task { await cache.image(large, pixels: 1200) }
        try await Task.sleep(for: .milliseconds(35))
        let skipped = Task { await cache.image(cancelled, pixels: 96) }
        try await Task.sleep(for: .milliseconds(35))
        let small = Task { await cache.image(thumbnail, pixels: 96) }
        try await Task.sleep(for: .milliseconds(35))
        let bigLast = Task { await cache.image(last, pixels: 1200) }
        skipped.cancel()

        let (loaded, bigImage, skippedImage, smallImage, lastImage) =
            await (active.value, bigFirst.value, skipped.value, small.value, bigLast.value)
        XCTAssertNotNil(loaded)
        XCTAssertNotNil(bigImage)
        XCTAssertNil(skippedImage)
        XCTAssertNotNil(smallImage)
        XCTAssertNotNil(lastImage)
        XCTAssertEqual(MockArtworkProtocol.urls, [start, large, thumbnail, last])
        XCTAssertEqual(MockArtworkProtocol.peakActiveRequests, 1)
    }

    func testSizedSourceIsPreservedAndCorruptDiskEntryIsReplaced() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Self.sourcePNG(side: 96)
        MockArtworkProtocol.configure(original)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let session = URLSession(configuration: config)
        let url = URL(string: "https://is1-ssl.mzstatic.com/a/96x96bb.png")!
        let image = await ArtworkCache(session: session, directory: folder).image(url, pixels: 96)
        XCTAssertNotNil(image)
        try await waitForDisk { !self.thumbnailFiles(in: folder).isEmpty }
        let file = try XCTUnwrap(thumbnailFiles(in: folder).first)
        XCTAssertEqual(try Data(contentsOf: file), original)
        try Data([0, 1, 2]).write(to: file)
        let repaired = await ArtworkCache(session: session, directory: folder).image(url, pixels: 96)
        XCTAssertEqual(repaired?.cgImage?.width, 96)
        XCTAssertEqual(MockArtworkProtocol.urls, [url, url])
        try await waitForDisk { (try? Data(contentsOf: file)) == original }

        try Data().write(to: file)
        let repairedEmpty = await ArtworkCache(session: session, directory: folder).image(url, pixels: 96)
        XCTAssertEqual(repairedEmpty?.cgImage?.width, 96)
        XCTAssertEqual(MockArtworkProtocol.urls, [url, url, url])
        try await waitForDisk { (try? Data(contentsOf: file)) == original }
    }

    func testDiscardedImagesCanReloadFromDiskWithoutAnotherDownload() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder)
        let url = URL(string: "https://images.example.com/artwork.png")!
        let first = await cache.image(url, pixels: 96)
        XCTAssertEqual(first?.cgImage?.width, 96)
        try await waitForDisk { !self.thumbnailFiles(in: folder).isEmpty }

        cache.discardDecodedImages()
        XCTAssertNil(cache.cached(url, pixels: 96))
        let restored = await cache.image(url, pixels: 96)
        XCTAssertEqual(restored?.cgImage?.width, 96)
        XCTAssertEqual(MockArtworkProtocol.urls, [url])
    }

    func testDecodedArtworkAndNextRequestDoNotWaitForDiskWrites() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Self.sourcePNG(side: 96)
        MockArtworkProtocol.configure(original)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let writeStarted = expectation(description: "First cache write begins")
        let allowWrite = DispatchSemaphore(value: 0)
        defer { allowWrite.signal() }
        let firstWrite = DispatchSemaphore(value: 1)
        defer { firstWrite.signal() }
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, maxConcurrentLoads: 1) { data, file in
            if firstWrite.wait(timeout: .now()) == .success {
                writeStarted.fulfill()
                _ = allowWrite.wait(timeout: .now() + 5)
            }
            try data.write(to: file, options: .atomic)
        }
        let first = URL(string: "https://images.example.com/first.png")!
        let next = URL(string: "https://images.example.com/next.png")!
        let displayed = expectation(description: "Both decoded images arrive during the first disk write")
        let rendering = Task {
            let firstImage = await cache.image(first, pixels: 96)
            let nextImage = await cache.image(next, pixels: 96)
            XCTAssertNotNil(firstImage)
            XCTAssertNotNil(nextImage)
            displayed.fulfill()
        }
        await fulfillment(of: [writeStarted], timeout: 3)
        await fulfillment(of: [displayed], timeout: 1.5)
        allowWrite.signal()
        await rendering.value
        XCTAssertEqual(MockArtworkProtocol.urls, [first, next])
        try await waitForDisk { self.thumbnailFiles(in: folder).count == 2 }
    }

    func testThumbnailLoadsWhileLargeArtworkIsWaitingForDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        MockArtworkProtocol.configure(Self.sourcePNG(side: 2048), delay: 0.1)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let writeStarted = expectation(description: "First large thumbnail reaches disk")
        let allowWrite = DispatchSemaphore(value: 0)
        let firstWrite = DispatchSemaphore(value: 1)
        defer { firstWrite.signal() }
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder) { data, file in
            if firstWrite.wait(timeout: .now()) == .success {
                writeStarted.fulfill()
                _ = allowWrite.wait(timeout: .now() + 6)
            }
            try data.write(to: file, options: .atomic)
        }
        defer { allowWrite.signal() }
        let largeURLs = (0..<6).map { URL(string: "https://images.example.com/large-\($0).png")! }
        let largeRequests = largeURLs.map { url in
            Task { await cache.image(url, pixels: 2048)?.cgImage?.width }
        }
        await fulfillment(of: [writeStarted], timeout: 4)
        let displayed = expectation(description: "Small image arrives before the large cache write finishes")
        let smallURL = URL(string: "https://images.example.com/small.png")!
        let small = Task {
            let start = ContinuousClock.now
            let width = await cache.image(smallURL, pixels: 96)?.cgImage?.width
            print("ARTWORK_SMALL_WAIT \(start.duration(to: .now))")
            displayed.fulfill()
            return width
        }
        await fulfillment(of: [displayed], timeout: 2)
        let startedLarge = MockArtworkProtocol.urls.count { largeURLs.contains($0) }
        XCTAssertEqual(startedLarge, 2)
        XCTAssertTrue(MockArtworkProtocol.urls.contains(smallURL))
        print("ARTWORK_LARGE_REQUESTS_DURING_WRITE \(startedLarge)")
        allowWrite.signal()
        let smallWidth = await small.value
        XCTAssertEqual(smallWidth, 96)
        for request in largeRequests {
            let width = await request.value
            XCTAssertEqual(width, 2048)
        }
        try await waitForDisk { self.thumbnailFiles(in: folder).count == 7 }
    }

    func testAbandonedLargeDownloadReleasesItsSlotForVisibleArtwork() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let discarded = URL(string: "https://images.example.com/old.png")!
        let retained = URL(string: "https://images.example.com/still-visible.png")!
        let visible = URL(string: "https://images.example.com/new.png")!
        MockArtworkProtocol.configure(Self.sourcePNG(side: 96), delays: [discarded: 2.5, retained: 1.8])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, diskByteLimit: 0)
        let old = Task { await cache.image(discarded, pixels: 1200) }
        let other = Task { await cache.image(retained, pixels: 1200) }
        try await waitForDisk { MockArtworkProtocol.urls.count == 2 }
        let displayed = expectation(description: "New large image uses the abandoned slot")
        let next = Task {
            let image = await cache.image(visible, pixels: 1200)
            XCTAssertNotNil(image)
            displayed.fulfill()
        }
        old.cancel()
        await fulfillment(of: [displayed], timeout: 1.3)
        await next.value
        let cancelled = await old.value
        let stillVisible = await other.value
        XCTAssertNil(cancelled)
        XCTAssertNotNil(stillVisible)
        XCTAssertEqual(MockArtworkProtocol.peakActiveRequests, 2)
    }

    func testDiskBudgetPrunesOldThumbnailsAndKeepsCurrentFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Self.sourcePNG(side: 96)
        let limit = original.count * 2
        let old = folder.appendingPathComponent("old.image")
        try Data(repeating: 1, count: limit).write(to: old)
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: old.path)
        let other = folder.appendingPathComponent("keep.txt")
        try Data([0]).write(to: other)
        MockArtworkProtocol.configure(original)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let cache = ArtworkCache(session: URLSession(configuration: config), directory: folder, diskByteLimit: limit)
        let image = await cache.image(URL(string: "https://is1-ssl.mzstatic.com/a/96x96bb.png")!, pixels: 96)
        XCTAssertNotNil(image)
        try await waitForDisk { !FileManager.default.fileExists(atPath: old.path) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        let stored = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "image" }
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(stored.first)), original)
    }

    func testPruningKeepsRecentlyReadArtworkEvenWhenItWasWrittenFirst() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = Self.sourcePNG(side: 96)
        let limit = original.count * 11 / 4
        MockArtworkProtocol.configure(original)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockArtworkProtocol.self]
        let session = URLSession(configuration: config)
        let reused = URL(string: "https://is1-ssl.mzstatic.com/reused/96x96bb.png")!
        let unused = URL(string: "https://is1-ssl.mzstatic.com/unused/96x96bb.png")!
        let newest = URL(string: "https://is1-ssl.mzstatic.com/newest/96x96bb.png")!

        let seed = ArtworkCache(session: session, directory: folder, diskByteLimit: limit)
        _ = await seed.image(reused, pixels: 96)
        try await waitForDisk { self.thumbnailFiles(in: folder).count == 1 }
        let reusedFile = try XCTUnwrap(thumbnailFiles(in: folder).first)
        _ = await seed.image(unused, pixels: 96)
        try await waitForDisk { self.thumbnailFiles(in: folder).count == 2 }
        let unusedFile = try XCTUnwrap(thumbnailFiles(in: folder).first { $0 != reusedFile })
        let originalDate = Date.now.addingTimeInterval(-3_600)
        try FileManager.default.setAttributes([.modificationDate: originalDate], ofItemAtPath: reusedFile.path)
        try FileManager.default.setAttributes([.modificationDate: originalDate + 60], ofItemAtPath: unusedFile.path)

        let cache = ArtworkCache(session: session, directory: folder, diskByteLimit: limit)
        let hit = await cache.image(reused, pixels: 96)
        XCTAssertNotNil(hit)
        XCTAssertEqual(MockArtworkProtocol.urls, [reused, unused])
        _ = await cache.image(newest, pixels: 96)
        try await waitForDisk {
            MockArtworkProtocol.urls.count == 3
                && self.thumbnailFiles(in: folder).count == 2
                && (!FileManager.default.fileExists(atPath: reusedFile.path)
                    || !FileManager.default.fileExists(atPath: unusedFile.path))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: reusedFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unusedFile.path))
        let usedBytes = try thumbnailFiles(in: folder).reduce(0) { total, file in
            total + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        XCTAssertLessThanOrEqual(usedBytes, limit)
        let reopened = await ArtworkCache(session: session, directory: folder, diskByteLimit: limit).image(reused, pixels: 96)
        XCTAssertNotNil(reopened)
        XCTAssertEqual(MockArtworkProtocol.urls, [reused, unused, newest])
    }

    private func thumbnailFiles(in folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "image" } ?? []
    }

    private func waitForDisk(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func sourcePNG(side: CGFloat = 2048) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { _ in
            UIColor.systemBlue.setFill()
            let margin = side / 32
            UIRectFill(CGRect(x: margin, y: margin, width: side - margin, height: side - margin))
        }
    }
}

private final class MockArtworkProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var data = Data()
    private static var requests: [URL] = []
    private static var delay: Double = 0
    private static var delays: [URL: Double] = [:]
    private static var firstResponse: Data?
    private static var firstDelay: Double?
    private static var stopped: [URL] = []
    private static var active = 0
    private static var peak = 0
    private var requesting = false
    static var urls: [URL] { lock.withLock { requests } }
    static var stoppedURLs: [URL] { lock.withLock { stopped } }
    static var peakActiveRequests: Int { lock.withLock { peak } }
    static func configure(_ data: Data, delay: Double = 0, delays: [URL: Double] = [:],
                          firstResponse: Data? = nil, firstDelay: Double? = nil) {
        lock.withLock {
            self.data = data
            requests = []
            self.delay = delay
            self.delays = delays
            self.firstResponse = firstResponse
            self.firstDelay = firstDelay
            stopped = []
            active = 0
            peak = 0
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (data, delay) = Self.lock.withLock {
            Self.requests.append(request.url!)
            Self.active += 1
            Self.peak = max(Self.peak, Self.active)
            requesting = true
            let isFirst = Self.requests.count == 1
            let data = isFirst ? (Self.firstResponse ?? Self.data) : Self.data
            let fallback = request.url.flatMap { Self.delays[$0] } ?? Self.delay
            return (data, isFirst ? (Self.firstDelay ?? fallback) : fallback)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            guard finishRequest() else { return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    private func finishRequest(cancelled: Bool = false) -> Bool {
        Self.lock.withLock {
            guard requesting else { return false }
            requesting = false
            Self.active -= 1
            if cancelled, let url = request.url { Self.stopped.append(url) }
            return true
        }
    }
    override func stopLoading() { _ = finishRequest(cancelled: true) }
}
