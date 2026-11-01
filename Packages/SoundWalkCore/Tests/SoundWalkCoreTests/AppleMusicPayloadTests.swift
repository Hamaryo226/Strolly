import XCTest
@testable import SoundWalkCore

final class AppleMusicPayloadTests: XCTestCase {
    func testArtistMotionUsesArtistVariantsAndMatchingIdentity() throws {
        let payload = try decode("""
        {"data":[{"id":"123","type":"artists","attributes":{"name":"Example","artwork":{"url":"https://example.com/{w}x{h}.jpg"},
        "editorialVideo":{"motionDetailSquare":{"video":"https://example.com/album.m3u8"},
        "motionArtistFullscreen16x9":{"video":"https://example.com/wide.m3u8"},
        "motionArtistSquare1x1":{"video":"https://example.com/artist.m3u8"}}}}]}
        """)
        XCTAssertEqual(payload.artistMotionInspection(resourceID: "123"), .available(URL(string: "https://example.com/artist.m3u8")!))
        XCTAssertEqual(payload.artistMotionInspection(resourceID: "456"), .missingResource)
        XCTAssertEqual(payload.data.first?.attributes?.name, "Example")
        let url = try XCTUnwrap(AppleMusicPayload.url(storefront: "jp", kind: "artists", id: "123"))
        XCTAssertEqual(url.path, "/v1/catalog/jp/artists/123")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "extend", value: "editorialVideo,editorialArtwork")])
        XCTAssertNil(AppleMusicPayload.url(storefront: "jp", kind: "artists", id: "123", lyrics: "lyrics"))
    }

    func testArtistLogoPreservesTransparencyAndTrimmedProportions() throws {
        let payload = try decode("""
        {"data":[{"id":"123","type":"artists","attributes":{"editorialArtwork":{
          "musicContentColorLogoTrimmed":{"url":"https://is1-ssl.mzstatic.com/image/thumb/logo/{w}x{h}bb.jpg","width":3508,"height":1435},
          "originalFlowcaseBrick":{"url":"https://example.com/not-a-logo.jpg"}
        }}}]}
        """)
        let logo = try XCTUnwrap(payload.artistLogo(resourceID: "123"))
        XCTAssertEqual(logo.url.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/logo/1200x491bb.png")
        XCTAssertEqual(logo.aspectRatio, 3508.0 / 1435.0, accuracy: 0.001)
        XCTAssertNil(payload.artistLogo(resourceID: "456"))
    }

    func testArtistLogoMissingUnsafeOrWrongResourceFallsBackToName() throws {
        for resource in [
            "{\"id\":\"123\",\"type\":\"artists\",\"attributes\":{}}",
            "{\"id\":\"123\",\"type\":\"artists\",\"attributes\":{\"editorialArtwork\":{\"originalFlowcaseBrick\":{\"url\":\"https://example.com/banner.png\"}}}}",
            "{\"id\":\"123\",\"type\":\"albums\",\"attributes\":{\"editorialArtwork\":{\"musicContentColorLogoTrimmed\":{\"url\":\"https://example.com/logo.png\"}}}}"
        ] {
            XCTAssertNil(try decode("{\"data\":[\(resource)]}").artistLogo(resourceID: "123"))
        }
        for unsafe in ["file:///tmp/logo.png", "http://example.com/logo.png", "https://user:secret@example.com/logo.png"] {
            XCTAssertNil(try decode("""
            {"data":[{"id":"123","type":"artists","attributes":{"editorialArtwork":{
            "musicContentColorLogoTrimmed":{"url":"\(unsafe)"}}}}]}
            """).artistLogo(resourceID: "123"))
        }
        let logo = try XCTUnwrap(try decode("""
        {"data":[{"id":"123","type":"artists","attributes":{"editorialArtwork":{
        "musicContentColorLogoTrimmed":{"url":"https://example.com/{w}x{h}.{f}","width":0,"height":0}}}}]}
        """).artistLogo(resourceID: "123"))
        XCTAssertEqual(logo.aspectRatio, 2.5)
        XCTAssertEqual(logo.url.absoluteString, "https://example.com/1200x480.png")
    }

    func testArtistMotionFallsBackFromUnsafeVariantAndDistinguishesOmission() throws {
        let payload = try decode("""
        {"data":[{"id":"123","attributes":{"editorialVideo":{
        "motionArtistSquare1x1":{"video":"http://example.com/insecure.m3u8"},
        "motionArtistFullscreen16x9":{"video":"https://user:secret@example.com/private.m3u8"},
        "motionArtistWide16x9":{"video":"https://example.com/wide.m3u8"}}}}]}
        """)
        XCTAssertEqual(payload.artistMotionInspection(resourceID: "123"), .available(URL(string: "https://example.com/wide.m3u8")!))
        XCTAssertEqual(try decode("{\"data\":[{\"id\":\"123\",\"attributes\":{}}]}")
            .artistMotionInspection(resourceID: "123"), .omittedVideoField)
        XCTAssertEqual(try decode("{\"data\":[{\"id\":\"123\",\"attributes\":{\"editorialVideo\":{}}}]}")
            .artistMotionInspection(resourceID: "123"), .emptyVideoField)
    }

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
        let url = try XCTUnwrap(AppleMusicPayload.url(storefront: "jp", kind: "songs", id: "123", lyrics: "syllable-lyrics"))
        XCTAssertEqual(url.host, "amp-api.music.apple.com")
        XCTAssertEqual(url.path, "/v1/catalog/jp/songs/123/syllable-lyrics")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.name, "l[lyrics]")
        for id in ["", "../1", "１２３", "1?foo=bar"] {
            XCTAssertNil(AppleMusicPayload.url(storefront: "jp", kind: "songs", id: id))
        }
        XCTAssertNil(AppleMusicPayload.url(storefront: "../us", kind: "songs", id: "1"))
        let album = try XCTUnwrap(AppleMusicPayload.url(storefront: "jp", kind: "albums", id: "456"))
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

    private func decode(_ json: String) throws -> AppleMusicPayload {
        try JSONDecoder().decode(AppleMusicPayload.self, from: Data(json.utf8))
    }
}
