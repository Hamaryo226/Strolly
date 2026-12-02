import Foundation

/// 歌詞の読み込み時に行の時刻を整理し、再生中は今の位置の周辺だけを調べる。
final class LyricPlaybackTimeline: Equatable, Sendable {
    let lines: [LyricLine]

    private static let leadMs = 350
    private static let finishMarginMs = 150
    private static let backwardTolerance = 2000
    private static let holdGapMs = 1000

    private struct Interval: Sendable {
        let id: Int
        let start: Int
        let end: Int
        let latestEnd: Int
    }

    private let ordered: Bool
    private let intervals: [Interval]
    private let changeTimes: [Int]
    private struct IndexedLine: Sendable {
        let index: Int
        let timing: LyricGlyphTiming?
    }
    private let indexedLines: [Int: IndexedLine]

    init(lines: [LyricLine]) {
        self.lines = lines
        ordered = zip(lines, lines.dropFirst()).allSatisfy { $0.ms <= $1.ms }
        var indexedLines: [Int: IndexedLine] = [:]
        indexedLines.reserveCapacity(lines.count)
        for (index, line) in lines.enumerated() {
            indexedLines[line.id] = IndexedLine(index: index, timing: line.isInterlude ? nil : LyricGlyphTiming(line))
        }
        self.indexedLines = indexedLines
        let sung = lines.filter { !$0.isInterlude }
        var intervals: [Interval] = []
        intervals.reserveCapacity(sung.count)
        var latestEnd = Int.min
        for (index, line) in sung.enumerated() {
            let next = index + 1 < sung.count ? sung[index + 1].ms : nil
            var end = line.endMs ?? next ?? line.ms + 6000
            if let next, next - end < Self.holdGapMs { end = max(end, next - Self.leadMs) }
            latestEnd = max(latestEnd, end)
            intervals.append(Interval(id: line.id, start: line.ms, end: end, latestEnd: latestEnd))
        }
        self.intervals = intervals
        // 先に出す歌い出しと、重なっている声が消える時刻の両方で判定し直す。
        var changeTimes = lines.map { $0.ms - Self.leadMs }
        changeTimes.append(contentsOf: intervals.map(\.end))
        changeTimes.append(contentsOf: lines.compactMap(\.endMs))
        self.changeTimes = changeTimes.sorted()
    }

    static func == (lhs: LyricPlaybackTimeline, rhs: LyricPlaybackTimeline) -> Bool {
        lhs === rhs || lhs.lines == rhs.lines
    }

    func index(of id: Int) -> Int? { indexedLines[id]?.index }

    func glyphTiming(for line: LyricLine) -> LyricGlyphTiming {
        if let entry = indexedLines[line.id], let timing = entry.timing, lines[entry.index] == line { return timing }
        // 曲の切り替わりで消えかけている行は、前の歌詞の時刻で描く。
        return LyricGlyphTiming(line)
    }

    func lineIndex(at ms: Int) -> Int? {
        guard ordered else { return lines.lastIndex { $0.ms <= ms } }
        let index = Self.upperBound(in: lines, at: ms, start: \.ms)
        return index == 0 ? nil : index - 1
    }

    /// 次の行は切り替えの動きの分、歌い出しより少し早く出す。
    func currentLine(heardMs: Int, previous: LyricLine?) -> LyricLine? {
        let ms = heardMs + Self.leadMs
        let now = lineIndex(at: ms).map { lines[$0] }
        if let previous, let now, now.ms < previous.ms, previous.ms - ms < Self.backwardTolerance { return previous }
        return now
    }

    func activeLines(heardMs: Int, current: LyricLine?) -> Set<Int> {
        var result: Set<Int> = []
        if let current, current.isInterlude { result.insert(current.id) }
        let ahead = heardMs + Self.leadMs
        if ordered {
            var index = Self.upperBound(in: intervals, at: ahead, start: \.start)
            while index > 0 {
                index -= 1
                let interval = intervals[index]
                // 手前の行がすべて歌い終わっていれば、これより前は調べなくてよい。
                if interval.latestEnd <= heardMs { break }
                if heardMs < interval.end { result.insert(interval.id) }
            }
        } else {
            for interval in intervals {
                guard interval.start <= ahead else { break }
                if heardMs < interval.end { result.insert(interval.id) }
            }
        }
        if result.isEmpty, let current, let end = current.endMs, heardMs < end { result.insert(current.id) }
        return result
    }

    /// 行の切り替わりまでは待機する。再生位置の補正を拾うため、最長でも250 msで再確認する。
    func updateDelay(after heardMs: Int) -> Duration {
        let index = Self.upperBound(in: changeTimes, at: heardMs, start: \.self)
        guard index < changeTimes.count else { return .milliseconds(250) }
        return .milliseconds(min(250, max(16, changeTimes[index] - heardMs)))
    }

    /// 間奏の点を塗る進み。次の行が出始める直前に塗り終える。
    func progress(_ line: LyricLine, heardMs: Int) -> CGFloat {
        let next: Int?
        if ordered {
            let index = Self.upperBound(in: lines, at: line.ms, start: \.ms)
            next = index < lines.count ? lines[index].ms : nil
        } else {
            next = lines.first { $0.ms > line.ms }?.ms
        }
        let deadline = max(line.ms + 1, (next ?? line.ms + 6000) - Self.leadMs - Self.finishMarginMs)
        return min(max(CGFloat(heardMs - line.ms) / CGFloat(deadline - line.ms), 0), 1)
    }

    private static func upperBound<Item>(in items: [Item], at ms: Int, start: KeyPath<Item, Int>) -> Int {
        var lower = 0
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if items[middle][keyPath: start] <= ms { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
}
