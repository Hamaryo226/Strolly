import XCTest
@testable import SoundWalkCore

final class AppleMusicResearchPayloadTests: XCTestCase {
    func testExactIdentityAndVariantPreference() throws {
        let payload = try decode("""
        {"data":[{"id":"123","attributes":{"editorialVideo":{
        "motionDetailTall":{"video":"https://example.com/tall.m3u8"},
        "motionDetailSquare":{"video":"https://example.com/square.m3u8"}}},
        "relationships":{"albums":{"data":[{"id":"456"},{"id":"../other"}]}}}]}
        """)
        XCTAssertEqual(payload.motionURL(resourceID: "123")?.lastPathComponent, "square.m3u8")
        XCTAssertNil(payload.motionURL(resourceID: "999"))
        XCTAssertEqual(payload.albumIDs(songID: "123"), ["456"])
        XCTAssertTrue(payload.albumIDs(songID: "999").isEmpty)
    }

    func testMissingAndUnsafeVideosFallBack() throws {
        for url in ["file:///tmp/video.mp4", "http://example.com/video.mp4", "https://user:secret@example.com/a"] {
            let payload = try decode("""
            {"data":[{"id":"1","attributes":{"editorialVideo":{"motionDetailSquare":{"video":"\(url)"}}}}]}
            """)
            XCTAssertNil(payload.motionURL(resourceID: "1"))
        }
        XCTAssertNil(try decode("{\"data\":[{\"id\":\"1\",\"attributes\":{}}]}").motionURL(resourceID: "1"))
    }

    func testLocalizedLyricsAndEmptyFallback() throws {
        XCTAssertEqual(try decode("""
        {"data":[{"attributes":{"ttmlLocalizations":"<tt>localized</tt>","ttml":"<tt>base</tt>"}}]}
        """).ttml, "<tt>localized</tt>")
        XCTAssertEqual(try decode("""
        {"data":[{"attributes":{"ttmlLocalizations":" ","ttml":"<tt>base</tt>"}}]}
        """).ttml, "<tt>base</tt>")
        XCTAssertNil(try decode("{\"data\":[]}").ttml)
    }

    func testRequestRejectsPathInjectionAndEncodesQuery() throws {
        let url = try XCTUnwrap(AppleMusicResearchPayload.url(storefront: "jp", kind: "songs", id: "123", lyrics: "syllable-lyrics"))
        XCTAssertEqual(url.host, "amp-api.music.apple.com")
        XCTAssertEqual(url.path, "/v1/catalog/jp/songs/123/syllable-lyrics")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.name, "l[lyrics]")
        for id in ["", "../1", "１２３", "1?foo=bar"] {
            XCTAssertNil(AppleMusicResearchPayload.url(storefront: "jp", kind: "songs", id: id))
        }
        XCTAssertNil(AppleMusicResearchPayload.url(storefront: "../us", kind: "songs", id: "1"))
        let album = try XCTUnwrap(AppleMusicResearchPayload.url(storefront: "jp", kind: "albums", id: "456"))
        XCTAssertFalse(URLComponents(url: album, resolvingAgainstBaseURL: false)!.queryItems!.contains { $0.name == "include" })
    }

    func testLocaleDictionarySelectsJapaneseAndSkipsEmptyEntries() throws {
        let payload = try decode("""
        {"data":[{"attributes":{"ttmlLocalizations":{"en":"<tt>English</tt>","ja-JP":"<tt>日本語</tt>","ja":" "}}}]}
        """)
        XCTAssertEqual(payload.ttml, "<tt>日本語</tt>")
        XCTAssertEqual(try decode("""
        {"data":[{"attributes":{"ttmlLocalizations":{},"ttml":"<tt>base</tt>"}}]}
        """).ttml, "<tt>base</tt>")
    }

    func testOmittedVideoIsNotExplicitAbsence() throws {
        XCTAssertEqual(try decode("""
        {"data":[{"id":"1","attributes":{}}]}
        """).motionInspection(resourceID: "1"), .omittedVideoField)
        XCTAssertEqual(try decode("""
        {"data":[{"id":"1","attributes":{"editorialVideo":{}}}]}
        """).motionInspection(resourceID: "1"), .emptyVideoField)
        XCTAssertEqual(try decode("{\"data\":[]}").motionInspection(resourceID: "1"), .missingResource)
    }

    func testUnrecognizedVideoVariantIsNotNoVideo() throws {
        let payload = try decode("""
        {"data":[{"id":"1","attributes":{"editorialVideo":{"futureVariant":{"video":"https://example.com/a.m3u8"}}}}]}
        """)
        XCTAssertEqual(payload.motionInspection(resourceID: "1"), .unsupportedVideoFields(["futureVariant"]))
    }

    func testAPIErrorSurvivesEvenWithoutData() throws {
        let payload = try decode("""
        {"errors":[{"status":"403","code":"FORBIDDEN"}]}
        """)
        XCTAssertEqual(payload.errors?.first?.status, "403")
        XCTAssertTrue(payload.data.isEmpty)
        XCTAssertThrowsError(try decode("{}"))
    }

    private func decode(_ json: String) throws -> AppleMusicResearchPayload {
        try JSONDecoder().decode(AppleMusicResearchPayload.self, from: Data(json.utf8))
    }
}
