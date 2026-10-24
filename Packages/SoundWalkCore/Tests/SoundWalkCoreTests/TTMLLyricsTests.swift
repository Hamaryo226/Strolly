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

    /// いまの Apple Music の形（head に歌う人・訳・読み・作詞作曲、div に歌のどの部分か）
    func testFullAppleDocument() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" \
        xmlns:ttm="http://www.w3.org/ns/ttml#metadata" itunes:timing="Word" xml:lang="en"><head><metadata>\
        <ttm:agent type="person" xml:id="v1"><ttm:name type="full">Alice</ttm:name></ttm:agent>\
        <ttm:agent type="person" xml:id="v2"/><ttm:agent type="group" xml:id="v3"/>\
        <iTunesMetadata xmlns="http://music.apple.com/lyric-ttml-internal" leadingSilence="0.5">\
        <translations><translation type="replacement" xml:lang="ja"><text for="L1">こんにちは<span ttm:role="x-bg">(ええ)</span></text>\
        <text for="L2">世界</text></translation></translations>\
        <transliterations><transliteration xml:lang="ja-Latn"><text for="L2"><span begin="3.0" end="3.5">se</span><span begin="3.5" end="4.0">kai</span></text>\
        </transliteration></transliterations>\
        <songwriters><songwriter>Alice A</songwriter><songwriter>Bob B</songwriter></songwriters></iTunesMetadata></metadata></head>\
        <body dur="3:00.000"><div begin="1.0" end="5.0" itunes:songPart="Verse" ttm:agent="v2">\
        <p begin="1.0" end="2.5" itunes:key="L1" ttm:agent="v1"><span begin="1.0" end="1.5">Hel</span><span begin="1.5" end="2.0">lo</span>\
        <span ttm:role="x-bg"><span begin="2.0" end="2.5">(yeah)</span></span></p>\
        <p begin="3.0" end="4.0" itunes:key="L2"><span begin="3.0" end="4.0">World</span></p></div>\
        <div itunes:songPart="Chorus"><p begin="5.0" end="6.0" ttm:agent="v3">All</p></div></body></tt>
        """
        let document = try XCTUnwrap(TTMLLyrics.parseDocument(ttml))
        XCTAssertEqual(document.timing, .word)
        XCTAssertEqual(document.language, "en")
        XCTAssertEqual(document.durationMs, 180_000)
        XCTAssertEqual(document.songwriters, ["Alice A", "Bob B"])
        XCTAssertEqual(document.agents["v1"]?.name, "Alice")
        XCTAssertTrue(document.isGroup("v3"))
        XCTAssertFalse(document.isGroup("v2"))
        XCTAssertTrue(document.isGroup("v1000"))
        XCTAssertEqual(document.translationLanguage, "ja")

        let lines = document.lines
        XCTAssertEqual(lines.map(\.text), ["Hello", "World", "All"])
        // 行の歌う人がなければ、まとまりの歌う人を引き継ぐ
        XCTAssertEqual(lines.map(\.agent), ["v1", "v2", "v3"])
        XCTAssertEqual(lines.map(\.songPart), ["Verse", "Verse", "Chorus"])
        XCTAssertEqual(lines[0].background, "yeah")
        XCTAssertEqual(lines[0].endMs, 2500)
        XCTAssertEqual(lines[0].translation?.text, "こんにちは")
        XCTAssertEqual(lines[0].translation?.background, "ええ")
        XCTAssertEqual(lines[0].translation?.language, "ja")
        XCTAssertEqual(lines[1].translation?.text, "世界")
        XCTAssertEqual(lines[1].transliteration?.text, "sekai")
        XCTAssertEqual(lines[1].transliteration?.words.map(\.startMs), [3000, 3500])
        XCTAssertNil(lines[2].translation)
    }

    /// 古い形: 訳・読みが行の中の span に書かれている
    func testInlineTranslation() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>\
        <p begin="1.0" end="2.0">愛してる<span ttm:role="x-roman">aishiteru</span><span ttm:role="x-translation" xml:lang="en">I love you</span></p>\
        </div></body></tt>
        """
        let line = try XCTUnwrap(TTMLLyrics.parse(ttml)?.first)
        XCTAssertEqual(line.text, "愛してる")
        XCTAssertEqual(line.transliteration?.text, "aishiteru")
        XCTAssertEqual(line.translation?.text, "I love you")
    }

    /// 終わりの代わりに長さ（dur）・改行（br）・時刻の書き方の違い
    func testDurationAndLineBreak() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div>\
        <p begin="00:00:01.000" dur="1500ms">One<br/>two</p><p begin="3s" dur="0.5s">Three</p></div></body></tt>
        """
        let lines = try XCTUnwrap(TTMLLyrics.parse(ttml))
        XCTAssertEqual(lines.map(\.text), ["One two", "Three"])
        XCTAssertEqual(lines.map(\.endMs), [2500, 3500])
    }

    /// 時刻のない歌詞（itunes:timing="None"）。時刻付きの行はないので parse は nil、文書には行が残る
    func testUntimed() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="None">\
        <body><div><p>First line</p><p>Second  line</p></div></body></tt>
        """
        XCTAssertNil(TTMLLyrics.parse(ttml))
        let document = try XCTUnwrap(TTMLLyrics.parseDocument(ttml))
        XCTAssertEqual(document.timing, TTMLLyrics.Timing.none)
        XCTAssertEqual(document.untimedLines, ["First line", "Second line"])
    }

    /// 音節が単語の中で分かれていても、文字ごとにどの音節から来たか分かる
    func testSyllableMapping() throws {
        let words = [LyricTiming.Word(startMs: 0, endMs: 400, text: "Hel"),
                     LyricTiming.Word(startMs: 400, endMs: 900, text: "lo "),
                     LyricTiming.Word(startMs: 1000, endMs: 2000, text: "world")]
        let result = try XCTUnwrap(LyricTiming.syllables(text: "Hello world", words: words))
        XCTAssertEqual(result.syllables, [0, 0, 0, 1, 1, -1, 2, 2, 2, 2, 2])
        XCTAssertEqual(result.spans.count, 11)
    }

    /// 後ろの声だけの行は、その声を本文にする
    func testBackgroundOnlyLine() throws {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body><div>\
        <p begin="1.0" end="2.0"><span ttm:role="x-bg"><span begin="1.0" end="1.5">(Ooh</span> <span begin="1.5" end="2.0">ooh)</span></span></p>\
        </div></body></tt>
        """
        let line = try XCTUnwrap(TTMLLyrics.parse(ttml)?.first)
        XCTAssertEqual(line.text, "Ooh ooh")
        XCTAssertEqual(line.words.map(\.startMs), [1000, 1500])
        XCTAssertEqual(line.background, "")
    }

    /// 括弧の中を後ろの声として分ける（行ごとの時刻・単語ごとの時刻）
    func testSplitBackgroundFromParentheses() throws {
        let plain = try XCTUnwrap(LyricTiming.splitBackground(text: "I love you (love you) baby (yeah)", words: []))
        XCTAssertEqual(plain.text, "I love you baby")
        XCTAssertEqual(plain.background, "love you yeah")
        XCTAssertTrue(plain.words.isEmpty)

        let japanese = try XCTUnwrap(LyricTiming.splitBackground(text: "君を待つ（待ってる）", words: []))
        XCTAssertEqual(japanese.text, "君を待つ")
        XCTAssertEqual(japanese.background, "待ってる")

        let words = [LyricTiming.Word(startMs: 0, endMs: 500, text: "Hello "),
                     LyricTiming.Word(startMs: 500, endMs: 900, text: "(hel"),
                     LyricTiming.Word(startMs: 900, endMs: 1200, text: "lo) "),
                     LyricTiming.Word(startMs: 1200, endMs: 1600, text: "world")]
        let timed = try XCTUnwrap(LyricTiming.splitBackground(text: "Hello (hello) world", words: words))
        XCTAssertEqual(timed.text, "Hello world")
        XCTAssertEqual(timed.words.map(\.startMs), [0, 900, 1200])
        XCTAssertEqual(timed.background, "hello")
        XCTAssertEqual(timed.backgroundWords.map(\.startMs), [500, 900])

        // 括弧がない・行全体が括弧の中なら分けない
        XCTAssertNil(LyricTiming.splitBackground(text: "No parentheses", words: []))
        XCTAssertNil(LyricTiming.splitBackground(text: "(Ooh ooh)", words: []))
    }
}
