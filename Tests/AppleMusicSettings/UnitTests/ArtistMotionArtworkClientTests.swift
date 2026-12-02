import Foundation
import XCTest

@MainActor
final class ArtistMotionArtworkClientTests: XCTestCase {
    func testAbandonedArtistRequestIsCancelledAndCanBeRetriedImmediately() async {
        let fixture = Transport()
        let started = expectation(description: "Started catalog request")
        let cancelled = expectation(description: "Cancelled catalog request")
        fixture.overrideStatus = { path, attempt in
            if path == "/v1/catalog/jp/artists/1", attempt == 1 {
                started.fulfill()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { cancelled.fulfill(); throw error }
            }
            return 200
        }
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        let first = Task { await client.artwork(id: "1", storefront: "jp") }
        await fulfillment(of: [started], timeout: 2)
        first.cancel()
        let abandoned = await first.value
        XCTAssertNil(abandoned)
        await fulfillment(of: [cancelled], timeout: 2)

        let next = await client.artwork(id: "1", storefront: "jp")
        let reopened = await client.artwork(id: "1", storefront: "jp")
        XCTAssertEqual(next?.videoURL?.lastPathComponent, "1.m3u8")
        XCTAssertEqual(reopened?.videoURL, next?.videoURL)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/1"), 2)
        XCTAssertEqual(fixture.count("/us/browse"), 1)
    }

    func testAbandonedBootstrapIsCancelledBeforeLoadingTheBundle() async {
        let fixture = Transport()
        let started = expectation(description: "Started landing request")
        let cancelled = expectation(description: "Cancelled landing request")
        fixture.overrideStatus = { path, attempt in
            if path == "/us/browse", attempt == 1 {
                started.fulfill()
                do { try await Task.sleep(for: .seconds(5)) }
                catch { cancelled.fulfill(); throw error }
            }
            return 200
        }
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        let request = Task { await client.artwork(id: "1", storefront: "jp") }
        await fulfillment(of: [started], timeout: 2)
        request.cancel()
        let abandoned = await request.value
        XCTAssertNil(abandoned)
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertEqual(fixture.count("/assets/index~fixture.js"), 0)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/1"), 0)

        let reopened = await client.artwork(id: "1", storefront: "jp")
        XCTAssertNotNil(reopened?.videoURL)
        XCTAssertEqual(fixture.count("/us/browse"), 2)
        XCTAssertEqual(fixture.count("/assets/index~fixture.js"), 1)
    }

    func testOneListenerLeavingKeepsTheCatalogRequestForTheOtherListener() async {
        let fixture = Transport()
        let response = AsyncStream<Void>.makeStream()
        defer { response.continuation.finish() }
        let started = expectation(description: "Started catalog request")
        fixture.overrideStatus = { path, attempt in
            if path == "/v1/catalog/jp/artists/1", attempt == 1 {
                started.fulfill()
                for await _ in response.stream { return 200 }
                throw CancellationError()
            }
            return 200
        }
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        let first = Task { await client.artwork(id: "1", storefront: "jp") }
        await fulfillment(of: [started], timeout: 2)

        let joining = expectation(description: "Another screen requested the same artist")
        let second = Task {
            joining.fulfill()
            return await client.artwork(id: "1", storefront: "jp")
        }
        await fulfillment(of: [joining], timeout: 2)
        first.cancel()
        let abandoned = await first.value
        XCTAssertNil(abandoned)
        response.continuation.yield(())
        let stillNeeded = await second.value
        XCTAssertNotNil(stillNeeded?.videoURL)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/1"), 1)
    }

    func testStorefrontsShareBootstrapAndKeepSeparateArtworkEntries() async {
        let fixture = Transport()
        fixture.overrideStatus = { path, _ in
            if path == "/us/browse" { try await Task.sleep(for: .milliseconds(40)) }
            return 200
        }
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        async let japan = client.artwork(id: "1", storefront: "jp")
        async let america = client.artwork(id: "1", storefront: "us")
        let (japaneseArtwork, americanArtwork) = await (japan, america)
        XCTAssertEqual(japaneseArtwork?.videoURL?.path, "/jp/1.m3u8")
        XCTAssertEqual(americanArtwork?.videoURL?.path, "/us/1.m3u8")
        XCTAssertEqual(fixture.count("/us/browse"), 1)
        XCTAssertEqual(fixture.count("/assets/index~fixture.js"), 1)
    }

    func testFullCacheKeepsRecentAndLogoOnlyArtwork() async {
        let fixture = Transport()
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        for id in 1...64 {
            _ = await client.artwork(id: String(id), storefront: "jp")
        }
        let logoOnly = await client.artwork(id: "2", storefront: "jp")
        XCTAssertNotNil(logoOnly?.logo)
        XCTAssertNil(logoOnly?.videoURL)
        _ = await client.artwork(id: "65", storefront: "jp")
        let recent = await client.artwork(id: "2", storefront: "jp")
        _ = await client.artwork(id: "1", storefront: "jp")
        XCTAssertEqual(recent?.logo, logoOnly?.logo)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/2"), 1)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/3"), 1)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/1"), 2)
    }

    func testTransportCancellationCanRetryAndServerFailureIsThrottled() async {
        let fixture = Transport()
        fixture.overrideStatus = { path, attempt in
            if path == "/v1/catalog/jp/artists/1", attempt == 1 { throw URLError(.cancelled) }
            return path == "/v1/catalog/jp/artists/3" ? 503 : 200
        }
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        let interrupted = await client.artwork(id: "1", storefront: "jp")
        let recovered = await client.artwork(id: "1", storefront: "jp")
        let failed = await client.artwork(id: "3", storefront: "jp")
        let throttled = await client.artwork(id: "3", storefront: "jp")
        XCTAssertNil(interrupted)
        XCTAssertNotNil(recovered?.videoURL)
        XCTAssertNil(failed)
        XCTAssertNil(throttled)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/1"), 2)
        XCTAssertEqual(fixture.count("/v1/catalog/jp/artists/3"), 1)
    }

    func testOldUnauthorizedResponseDoesNotDiscardTheRefreshedToken() async {
        let fixture = Transport()
        let response = AsyncStream<Void>.makeStream()
        defer { response.continuation.finish() }
        let started = expectation(description: "Started request with the old token")
        fixture.overrideStatus = { path, _ in
            if path == "/v1/catalog/jp/artists/1" {
                started.fulfill()
                for await _ in response.stream { return 403 }
                throw CancellationError()
            }
            return path == "/v1/catalog/jp/artists/3" ? 401 : 200
        }
        let client = ArtistMotionArtworkClient(loadData: fixture.loader)
        let oldRequest = Task { await client.artwork(id: "1", storefront: "jp") }
        await fulfillment(of: [started], timeout: 2)

        let unauthorized = await client.artwork(id: "3", storefront: "jp")
        let refreshed = await client.artwork(id: "4", storefront: "jp")
        XCTAssertNil(unauthorized)
        XCTAssertNotNil(refreshed?.videoURL)
        XCTAssertEqual(fixture.count("/us/browse"), 2)
        response.continuation.yield(())
        let old = await oldRequest.value
        XCTAssertNil(old)
        let later = await client.artwork(id: "5", storefront: "jp")
        XCTAssertNotNil(later?.videoURL)
        XCTAssertEqual(fixture.count("/us/browse"), 2)
    }
}

@MainActor
private final class Transport {
    private var requests: [String: Int] = [:]
    var overrideStatus: ((String, Int) async throws -> Int)?
    var loader: ArtistMotionArtworkClient.LoadData {
        { [self] request in try await load(request) }
    }

    func count(_ path: String) -> Int { requests[path, default: 0] }

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try XCTUnwrap(request.url)
        let path = url.path
        requests[path, default: 0] += 1
        let status = try await overrideStatus?(path, count(path)) ?? 200
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        guard status == 200 else { return (Data(), response) }
        let content: String
        switch path {
        case "/us/browse":
            content = #"<script src="/assets/index~fixture.js"></script>"#
        case "/assets/index~fixture.js":
            let header = base64URL(#"{"alg":"ES256","typ":"JWT"}"#)
            let expiry = Int(Date.now.timeIntervalSince1970) + 3600
            let claims = base64URL("{\"exp\":\(expiry),\"fixture\":\(count(path))}")
            content = "let fixture='\(header).\(claims).syntheticSignature'"
        default:
            let id = url.lastPathComponent
            let storefront = url.pathComponents[3]
            let attributes = id == "2"
                ? #""editorialArtwork":{"musicContentColorLogoTrimmed":{"url":"https://example.com/logo.png"}}"#
                : #""editorialVideo":{"motionArtistWide16x9":{"video":"https://example.com/\#(storefront)/\#(id).m3u8"}}"#
            content = #"{"data":[{"id":"\#(id)","type":"artists","attributes":{\#(attributes)}}]}"#
        }
        return (Data(content.utf8), response)
    }

    private func base64URL(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }
}
