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
        let wide = URL(string: "https://is1-ssl.mzstatic.com/a/3000x1500bb.jpg")!
        XCTAssertEqual(ArtworkCache.pixels(for: wide, width: 100, height: 100, scale: 2), 540)
        XCTAssertEqual(ArtworkCache.pixels(for: wide, width: 100, height: 100, scale: 2, fills: false), 240)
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

    private static func sourcePNG() -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 2048, height: 2048), format: format).pngData { _ in
            UIColor.systemBlue.setFill()
            UIRectFill(CGRect(x: 64, y: 64, width: 1984, height: 1984))
        }
    }
}

private final class MockArtworkProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var data = Data()
    private static var requests: [URL] = []
    private static var delay: Double = 0
    static var urls: [URL] { lock.withLock { requests } }
    static func configure(_ data: Data, delay: Double = 0) { lock.withLock { self.data = data; requests = []; self.delay = delay } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let data = Self.lock.withLock { Self.requests.append(request.url!); return Self.data }
        let delay = Self.lock.withLock { Self.delay }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {}
}
