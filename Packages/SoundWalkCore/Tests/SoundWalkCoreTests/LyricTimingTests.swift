import XCTest
@testable import SoundWalkCore

final class LyricTimingTests: XCTestCase {
    typealias Word = LyricTiming.Word

    func testBluetoothDelayIsNotSubtractedAgain() {
        // ミュージックの再生位置は Bluetooth の遅れを見込み済み。差し引くと塗りが遅れる
        XCTAssertEqual(LyricTiming.outputDelayMs(reportedSeconds: 0.475, isBluetooth: true), 0)
        let word = LyricTiming.Span(start: 1000, end: 1500)
        XCTAssertEqual(word.progress(at: Double(1250 - LyricTiming.outputDelayMs(reportedSeconds: 0.2, isBluetooth: true))), 0.5)
        // ほかの出力は報告どおり、300ms まで
        XCTAssertEqual(LyricTiming.outputDelayMs(reportedSeconds: 0.012, isBluetooth: false), 12)
        XCTAssertEqual(LyricTiming.outputDelayMs(reportedSeconds: 0.475, isBluetooth: false), 300)
    }

    func testInvalidOutputDelayDoesNotProduceInvalidClock() {
        for delay in [Double.nan, .infinity, -.infinity, -0.1, 0] {
            XCTAssertEqual(LyricTiming.outputDelayMs(reportedSeconds: delay, isBluetooth: false), 0)
            XCTAssertEqual(LyricTiming.outputDelayMs(reportedSeconds: delay, isBluetooth: true), 0)
        }
    }

    func testOnlySourceWordTimesEnableWordSynchronization() throws {
        XCTAssertFalse(LyricTiming.hasTimedWords([]))
        XCTAssertFalse(LyricTiming.hasTimedWords([Word(startMs: -1, endMs: 100, text: "Hello")]))
        XCTAssertFalse(LyricTiming.hasTimedWords([Word(startMs: 100, endMs: 50, text: "Hello")]))
        XCTAssertFalse(LyricTiming.hasTimedWords([Word(startMs: 0, endMs: 100, text: " ")]))
        let tagged = try XCTUnwrap(LyricTiming.parseWordTags("<00:01.00>Hello <00:01.50>world<00:02.00>",
                                                           lineStartMs: 1000, fallbackEndMs: 3000))
        XCTAssertTrue(LyricTiming.hasTimedWords(tagged.words))
        XCTAssertEqual(try XCTUnwrap(LyricTiming.spans(text: tagged.text, words: tagged.words)).last?.end, 2000)
    }

    func testJapaneseCharacterWordsMatchExactly() throws {
        let words = [Word(startMs: 1000, endMs: 1400, text: "君"), Word(startMs: 1400, endMs: 1600, text: "が"),
                     Word(startMs: 1600, endMs: 2600, text: "好"), Word(startMs: 2600, endMs: 2800, text: "き")]
        let spans = try XCTUnwrap(LyricTiming.spans(text: "君が好き", words: words))
        XCTAssertEqual(spans.map(\.start), [1000, 1400, 1600, 2600])
        XCTAssertEqual(spans.map(\.end), [1400, 1600, 2600, 2800])
        // 伸ばして歌う「好」の途中では、その文字の途中まで
        XCTAssertEqual(spans[2].progress(at: 2100), 0.5, accuracy: 0.001)
    }

    func testLineSpacesAndWidthDifferencesStillAlign() throws {
        // 行には空白と全角の英字、時刻の単語は半角で空白なし
        let words = [Word(startMs: 0, endMs: 300, text: "I"), Word(startMs: 300, endMs: 900, text: "love"),
                     Word(startMs: 900, endMs: 1500, text: "you")]
        let spans = try XCTUnwrap(LyricTiming.spans(text: "Ｉ love you!", words: words))
        XCTAssertEqual(spans.count, 11)
        XCTAssertEqual(spans[0], .init(start: 0, end: 300))
        // 「love」の4文字で 300〜900 を分ける
        XCTAssertEqual(spans[2].start, 300, accuracy: 0.001)
        XCTAssertEqual(spans[5].end, 900, accuracy: 0.001)
        // 空白と「!」は一瞬（前後の間に入る）
        XCTAssertEqual(spans[1].start, spans[1].end, accuracy: 0.001)
        XCTAssertEqual(spans[10].end - spans[10].start, 0, accuracy: 0.001)
    }

    func testHiraganaAndKatakanaCompareEqual() throws {
        let words = [Word(startMs: 0, endMs: 500, text: "ア"), Word(startMs: 500, endMs: 1000, text: "イ")]
        let spans = try XCTUnwrap(LyricTiming.spans(text: "あい", words: words))
        XCTAssertEqual(spans.map(\.end), [500, 1000])
    }

    func testDifferentLyricsAreRejected() {
        let words = [Word(startMs: 0, endMs: 500, text: "全然"), Word(startMs: 500, endMs: 1000, text: "違う")]
        XCTAssertNil(LyricTiming.spans(text: "hello world", words: words))
    }

    func testUnmatchedCharactersAreFilledBetweenNeighbours() throws {
        // 時刻の側に「ー」がない
        let words = [Word(startMs: 0, endMs: 400, text: "ラ"), Word(startMs: 1000, endMs: 1400, text: "ブ")]
        let spans = try XCTUnwrap(LyricTiming.spans(text: "ラーブ", words: words))
        XCTAssertEqual(spans[1].start, 400, accuracy: 0.001)
        XCTAssertEqual(spans[1].end, 1000, accuracy: 0.001)
    }

    func testEstimatedSpansWeighKanjiAndSkipPunctuation() {
        let spans = LyricTiming.estimatedSpans(text: "空、あ", startMs: 0, deadlineMs: 1400)
        // 漢字 1.8拍・読点 0・かな 1拍 → 2.8拍を、次の行までの 1400ms に割り振る
        XCTAssertEqual(spans[0].end, 900, accuracy: 0.5)
        XCTAssertEqual(spans[1].end - spans[1].start, 0, accuracy: 0.001)
        XCTAssertEqual(spans[2].end, 1400, accuracy: 0.5)
    }

    func testEstimatedSpansDoNotCrawlThroughLongGaps() {
        // 4拍の行の次が9秒後でも、拍の長さの見込み（4×650ms）で塗り終える
        let spans = LyricTiming.estimatedSpans(text: "あいうえ", startMs: 0, deadlineMs: 9000)
        XCTAssertEqual(spans.last!.end, 4 * LyricTiming.maxMsPerBeat, accuracy: 0.5)
        // 1拍だけでも、下限の長さはかける
        XCTAssertEqual(LyricTiming.estimatedSpans(text: "あ", startMs: 0, deadlineMs: 9000).last!.end,
                       LyricTiming.minimumLineMs, accuracy: 0.5)
    }

    func testEnglishSyllablesWeighWords() {
        XCTAssertEqual(LyricTiming.syllables(in: "beautiful"), 3)
        XCTAssertEqual(LyricTiming.syllables(in: "love"), 1)
        XCTAssertEqual(LyricTiming.syllables(in: "I"), 1)
        let weights = LyricTiming.beatWeights(Array("go home"))
        // 「go」1音節を2文字で、空白は0、「home」1音節を4文字で
        XCTAssertEqual(weights[0], 0.5, accuracy: 0.001)
        XCTAssertEqual(weights[2], 0)
        XCTAssertEqual(weights[3], 0.25, accuracy: 0.001)
    }

    func testWordTaggedLRCLine() throws {
        let parsed = try XCTUnwrap(LyricTiming.parseWordTags(" <00:12.00> Hello <00:12.50> world <00:13.20>",
                                                             lineStartMs: 12000, fallbackEndMs: 15000))
        XCTAssertEqual(parsed.text, "Hello world")
        XCTAssertEqual(parsed.endMs, 13200)
        let spans = try XCTUnwrap(LyricTiming.spans(text: parsed.text, words: parsed.words))
        XCTAssertEqual(spans.first!.start, 12000, accuracy: 0.001)
        XCTAssertEqual(spans.last!.end, 13200, accuracy: 0.001)
        XCTAssertEqual(spans[6].start, 12500, accuracy: 0.001)
    }

    func testWordTaggedLineWithoutClosingTagRunsToNextLine() throws {
        let parsed = try XCTUnwrap(LyricTiming.parseWordTags("<00:01.00>ねえ<00:01.60>聞いて",
                                                             lineStartMs: 1000, fallbackEndMs: 4000))
        XCTAssertEqual(parsed.text, "ねえ聞いて")
        XCTAssertEqual(parsed.endMs, 4000)
    }

    func testPlainLineHasNoWordTags() {
        XCTAssertNil(LyricTiming.parseWordTags("ただの歌詞", lineStartMs: 0, fallbackEndMs: 1000))
    }
}
