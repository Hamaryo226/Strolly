import XCTest
@testable import SoundWalkCore

final class TTMLLyricsTests: XCTestCase {
    func testTimes() {
        XCTAssertEqual(TTMLLyrics.milliseconds("12.345"), 12345)
        XCTAssertEqual(TTMLLyrics.milliseconds("1:02.5"), 62500)
        XCTAssertEqual(TTMLLyrics.milliseconds("00:01:02.250"), 62250)
        XCTAssertEqual(TTMLLyrics.milliseconds("3.2s"), 3200)
        XCTAssertNil(TTMLLyrics.milliseconds("abc"))
    }

    func testLineTimed() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" itunes:timing="Line"><head><metadata><translation>訳</translation></metadata></head>
        <body><div begin="10.0" end="20.0"><p begin="10.0" end="14.5">Hello world</p><p begin="15.0" end="19.0">二行目</p></div></body></tt>
        """
        let lines = try XCTUnwrap(TTMLLyrics.parse(ttml))
        XCTAssertEqual(lines.map(\.text), ["Hello world", "二行目"])
        XCTAssertEqual(lines[0].startMs, 10000)
        XCTAssertEqual(lines[0].endMs, 14500)
        XCTAssertTrue(lines[0].words.isEmpty)
    }

    func testSyllablesAndBackgroundVocals() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>\
        <p begin="1:00.000" end="1:03.000"><span begin="1:00.000" end="1:00.400">Hel</span><span begin="1:00.400" end="1:00.900">lo</span> \
        <span begin="1:01.000" end="1:02.000">world</span><span ttm:role="x-bg"><span begin="1:02.000" end="1:03.000">(yeah)</span></span></p>\
        </div></body></tt>
        """
        let line = try XCTUnwrap(TTMLLyrics.parse(ttml)?.first)
        XCTAssertEqual(line.text, "Hello world")
        XCTAssertEqual(line.words.map(\.text), ["Hel", "lo ", "world"])
        XCTAssertEqual(line.words.map(\.startMs), [60000, 60400, 61000])
        XCTAssertEqual(line.words.last?.endMs, 62000)
        XCTAssertEqual(line.background, "yeah")
        XCTAssertEqual(line.backgroundWords.map(\.text), ["yeah"])
        XCTAssertEqual(line.backgroundWords.first?.startMs, 62000)
    }

    func testDuetAgent() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>\
        <p begin="1.0" end="2.0" ttm:agent="v1">One</p><p begin="2.0" end="3.0" ttm:agent="v2">Two</p></div></body></tt>
        """
        let lines = try XCTUnwrap(TTMLLyrics.parse(ttml))
        XCTAssertEqual(lines.map(\.agent), ["v1", "v2"])
        XCTAssertEqual(lines.map(\.background), ["", ""])
    }
}
