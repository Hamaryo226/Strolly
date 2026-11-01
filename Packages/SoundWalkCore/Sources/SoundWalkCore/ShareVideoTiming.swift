import Foundation

/// 写真・曲・出力映像の時計を結ぶ。端末の音声出力遅延は完成ファイルには適用しない。
public enum ShareVideoTiming {
    public static func songPosition(at date: Date, runs: [PlayRun]) -> Int? {
        guard let run = runs.last(where: { $0.wallStart <= date && date <= $0.wallEnd }),
              run.songStartMs >= 0, run.songEndMs >= run.songStartMs else { return nil }
        return min(run.songEndMs, run.songStartMs + Int((date.timeIntervalSince(run.wallStart) * 1000).rounded()))
    }

    public struct Clip: Equatable, Sendable {
        public let startMs: Int
        public let durationMs: Int
        public init(startMs: Int, durationMs: Int, songDurationMs: Int?) {
            let end = songDurationMs.flatMap { $0 > 0 ? $0 : nil }
            let start = min(max(0, startMs), end.map { max(0, $0 - 1) } ?? Int.max - 30_000)
            self.startMs = start
            self.durationMs = min(max(1, durationMs), end.map { $0 - start } ?? 30_000, 30_000)
        }
        public func songMs(atVideoSeconds seconds: Double) -> Int {
            guard seconds.isFinite else { return startMs }
            return startMs + Int((min(max(0, seconds), Double(durationMs) / 1000) * 1000).rounded())
        }
        /// 音源ファイル先頭が曲の途中でも、歌詞と同じ位置から切り出す。
        public func audioStartMs(fileStartsAtSongMs origin: Int, fileDurationMs: Int) -> Int? {
            let start = startMs - max(0, origin)
            guard start >= 0, start <= fileDurationMs, durationMs <= fileDurationMs - start else { return nil }
            return start
        }
    }
}
