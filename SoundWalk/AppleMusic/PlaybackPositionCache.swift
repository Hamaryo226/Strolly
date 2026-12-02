import Foundation
import MusicKit

/// 同じキュー項目・同じ再生状態について、直前に実測した位置を共有する。
struct PlaybackPositionCache {
    static let reuseAge: Duration = .milliseconds(125)

    struct Context: Equatable {
        let entryID: String?
        let session: UInt64
        let queueVersion: UInt64
        let status: MusicPlayer.PlaybackStatus
    }

    struct Sample: Sendable {
        let entryID: String?
        let at: Date
        let seconds: TimeInterval
        let isPlaying: Bool
    }

    private var recent: (sample: Sample, context: Context, measuredAt: ContinuousClock.Instant)?

    mutating func read(context: Context, queueIsSynchronized: Bool, maximumAge: Duration,
                       now: () -> ContinuousClock.Instant = { .now }, readSeconds: () -> TimeInterval) -> Sample {
        let reusable = queueIsSynchronized && context.entryID != nil
        if reusable, maximumAge > .zero, let recent, recent.context == context,
           recent.measuredAt.duration(to: now()) < maximumAge {
            return recent.sample
        }
        let seconds = readSeconds()
        // 記録にも渡すため、再利用時も実測した時刻を保つ。
        let sample = Sample(entryID: context.entryID, at: .now, seconds: seconds, isPlaying: context.status == .playing)
        if reusable, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 2000 {
            recent = (sample, context, now())
        } else {
            recent = nil
        }
        return sample
    }

    mutating func clear() { recent = nil }
}
