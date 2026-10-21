import XCTest
@testable import SoundWalkCore

final class LyricsQueryTests: XCTestCase {
    func testTitleVariantsDropSpotifyDecorations() {
        XCTAssertEqual(LyricsQuery.titleVariants("Here Comes The Sun - Remastered 2009"),
                       ["Here Comes The Sun - Remastered 2009", "Here Comes The Sun"])
        XCTAssertEqual(LyricsQuery.titleVariants("マトリョシカ - ORIGINAL").last, "マトリョシカ")
        XCTAssertEqual(LyricsQuery.titleVariants("WOKE UP REMIXX (feat. JAKOPS)").last, "WOKE UP REMIXX")
        XCTAssertEqual(LyricsQuery.titleVariants("夜に駆ける（TV size）").last, "夜に駆ける")
        XCTAssertEqual(LyricsQuery.titleVariants("Song [Live]").last, "Song")
        // 飾りがなければ1つだけ
        XCTAssertEqual(LyricsQuery.titleVariants("鬼ごっこ"), ["鬼ごっこ"])
    }

    func testArtistVariantsTakeTheFirstArtist() {
        XCTAssertEqual(LyricsQuery.artistVariants("XG, JAKOPS").first, "XG")
        XCTAssertEqual(LyricsQuery.artistVariants("YOASOBI & Ayase").first, "YOASOBI")
        XCTAssertEqual(LyricsQuery.artistVariants("Artist、Other").first, "Artist")
        XCTAssertTrue(LyricsQuery.artistVariants("歌手 (CV:声優)").contains("歌手"))
    }

    func testNamesMatchIgnoringWidthCaseAndSpaces() {
        XCTAssertTrue(LyricsQuery.matches("ＹＯＡＳＯＢＩ", "yoasobi"))
        XCTAssertTrue(LyricsQuery.matches("Mrs. GREEN APPLE", "Mrs GREEN APPLE"))
        XCTAssertTrue(LyricsQuery.matches("春野", "春野"))
        XCTAssertFalse(LyricsQuery.matches("春野", "秋山"))
        XCTAssertFalse(LyricsQuery.matches("", "a"))
    }
}
