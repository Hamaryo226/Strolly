import Foundation
import SoundWalkCore
import XCTest

@MainActor
final class LyricUpdateTimingTests: XCTestCase {
    func testUniformStylesDoNotReadThePlayhead() {
        var line = LyricLine(id: 0, ms: 0, text: "歌う")
        line.words = [.init(startMs: 0, endMs: 1000, text: line.text)]
        line.spans = [.init(start: 0, end: 500), .init(start: 500, end: 1000)]
        line.background = "声"
        let timing = LyricGlyphTiming(line)
        var reads = 0
        func position() -> Int {
            reads += 1
            return 100
        }

        XCTAssertEqual(timing.glyphs(heardMs: position(), active: false), .uniform(.init(fill: 1, lift: 1)))
        XCTAssertEqual(timing.glyphs(heardMs: position(), active: true, swept: false), .uniform(.init(fill: 1)))
        XCTAssertEqual(timing.backgroundGlyphs(heardMs: position(), active: false), .uniform(.init()))
        XCTAssertEqual(timing.backgroundGlyphs(heardMs: position()), .uniform(.init(fill: 1)))
        XCTAssertEqual(reads, 0)

        let animated = timing.glyphs(heardMs: position(), active: true)
        XCTAssertEqual(expanded(animated, count: 2), [.init(fill: 0.5, lift: 0.75), .init()])
        XCTAssertEqual(reads, 1)
    }

    func testStylesMatchEveryGraphemeForOrderedAndUnorderedTimings() {
        let text = "あe\u{301}👩‍🎨。"
        let ordered: [LyricTiming.Span] = [.init(start: 500, end: 850), .init(start: 750, end: 1950),
                                          .init(start: 1600, end: 2300), .init(start: 2300, end: 2300)]
        for spans in [ordered, [ordered[2], ordered[0], ordered[3], ordered[1]]] {
            var line = LyricLine(id: 0, ms: 500, text: text)
            line.words = [.init(startMs: 500, endMs: 2300, text: text)]
            line.spans = spans
            line.background = text
            line.backgroundWords = line.words
            line.backgroundSpans = spans.reversed()
            let timing = LyricGlyphTiming(line)
            for position in stride(from: 0, through: 2700, by: 25) {
                let ms = Double(position + 150)
                func styles(_ spans: [LyricTiming.Span]) -> [LyricGlyphStyle] {
                    spans.map {
                        let fill = CGFloat($0.progress(at: ms))
                        return .init(fill: fill, lift: fill * (2 - fill))
                    }
                }
                let main = timing.glyphs(heardMs: position, active: true)
                let background = timing.backgroundGlyphs(heardMs: position)
                XCTAssertEqual(expanded(main, count: 4), styles(spans))
                XCTAssertEqual(expanded(background, count: 4), styles(line.backgroundSpans))
                if case let .timed(completed, changing, glyphs, remaining) = main {
                    XCTAssertEqual(String(completed) + String(changing) + String(remaining), text)
                    XCTAssertEqual(changing.count, glyphs.count)
                }
            }
        }
    }

    func testFinishedAndUnstartedCharactersStayOutsideTheMovingGlyphs() {
        var line = LyricLine(id: 0, ms: 0, text: "あいうえ")
        line.words = [.init(startMs: 0, endMs: 2000, text: line.text)]
        line.spans = (0..<4).map { .init(start: Double($0 * 500), end: Double(($0 + 1) * 500)) }
        let timing = LyricGlyphTiming(line)
        XCTAssertEqual(timing.glyphs(heardMs: -300, active: true), .uniform(.init()))
        XCTAssertEqual(timing.glyphs(heardMs: 1000, active: true),
                       .timed(completed: "あい", changing: "う", glyphs: [.init(fill: 0.3, lift: 0.3 * 1.7)],
                              remaining: "え"))
        XCTAssertEqual(timing.glyphs(heardMs: 2100, active: true), .uniform(.completed))
    }

    func testSustainedWordCanStillGlowAfterItsFirstLetterFinishes() {
        var line = LyricLine(id: 0, ms: 0, text: "ab!")
        line.words = [.init(startMs: 0, endMs: 2000, text: "ab")]
        line.spans = [.init(start: 0, end: 400), .init(start: 400, end: 2000), .init(start: 2000, end: 2000)]
        line.syllables = [0, 0, -1]
        let timing = LyricGlyphTiming(line)
        let styles = expanded(timing.glyphs(heardMs: 600, active: true), count: 3)
        XCTAssertEqual(styles[0].fill, 1)
        XCTAssertGreaterThan(styles[0].glow, 0)
        XCTAssertEqual(styles[2], .init())
        XCTAssertEqual(timing.glyphs(heardMs: 2200, active: true), .uniform(.completed))
    }

    private func expanded(_ styles: LyricGlyphStyles, count: Int) -> [LyricGlyphStyle] {
        switch styles {
        case .uniform(let style):
            Array(repeating: style, count: count)
        case let .timed(completed, _, glyphs, remaining):
            Array(repeating: .completed, count: completed.count) + glyphs + Array(repeating: .init(), count: remaining.count)
        }
    }

    func testUpdateTimingIncludesLineStartsAndOverlappingVoiceEnds() {
        let timeline = LyricPlaybackTimeline(lines: [
            LyricLine(id: 0, ms: 1000, text: "First voice", endMs: 1800),
            LyricLine(id: 1, ms: 1400, text: "Second voice", endMs: 2100),
            LyricLine(id: 2, ms: 2400, text: ""),
            LyricLine(id: 3, ms: 6000, text: "Final line"),
        ])

        XCTAssertEqual(timeline.updateDelay(after: 0), .milliseconds(250))
        XCTAssertEqual(timeline.updateDelay(after: 600), .milliseconds(50))
        XCTAssertEqual(timeline.updateDelay(after: 645), .milliseconds(16))
        XCTAssertEqual(timeline.updateDelay(after: 1750), .milliseconds(50))
        XCTAssertEqual(timeline.activeLines(heardMs: 1799, current: nil), [0, 1])
        XCTAssertEqual(timeline.activeLines(heardMs: 1800, current: nil), [1])
        XCTAssertEqual(timeline.updateDelay(after: 2050), .milliseconds(50))
        XCTAssertEqual(timeline.currentLine(heardMs: 2050, previous: nil)?.id, 2)
        XCTAssertEqual(timeline.updateDelay(after: 20_000), .milliseconds(250))
    }

    func testClockSignalsSeeksAndCorrectionsWithoutRestartingForNormalProgress() {
        let clock = PlaybackDisplayClock()
        let key = PlaybackDisplayClock.Key(entryID: "entry", trackID: "song")
        let observedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let now = ContinuousClock.now
        clock.observe(.init(key: key, milliseconds: 1000, observedAt: observedAt, isPlaying: true), at: now)
        let firstRevision = clock.playheadRevision
        clock.observe(.init(key: key, milliseconds: 1280, observedAt: observedAt + 0.25, isPlaying: true),
                      at: now + .milliseconds(250))
        XCTAssertEqual(clock.playheadRevision, firstRevision)

        clock.observe(.init(key: key, milliseconds: 7950, observedAt: observedAt + 0.5, isPlaying: true),
                      at: now + .milliseconds(500))
        XCTAssertEqual(clock.playheadRevision, firstRevision + 1)
        clock.applyCommand(.init(key: key, milliseconds: 3000, observedAt: observedAt + 1, isPlaying: true),
                           at: now + .seconds(1))
        XCTAssertEqual(clock.playheadRevision, firstRevision + 2)
        clock.observe(.init(key: key, milliseconds: 8400, observedAt: observedAt + 1.1, isPlaying: true),
                      at: now + .milliseconds(1100))
        XCTAssertEqual(clock.playheadRevision, firstRevision + 2)
        XCTAssertEqual(clock.sample(for: key)?.milliseconds, 3000)
    }
}
