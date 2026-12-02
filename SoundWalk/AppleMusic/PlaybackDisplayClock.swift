import Foundation
import Observation

/// 再生バーと歌詞に使う、最後に確認した位置と時刻。
@MainActor @Observable
final class PlaybackDisplayClock {
    struct Key: Equatable {
        let entryID: String
        let trackID: String
    }

    struct Sample {
        let key: Key
        let milliseconds: Int
        let observedAt: Date
        let isPlaying: Bool

        init(key: Key, milliseconds: Int, observedAt: Date, isPlaying: Bool) {
            self.key = key
            self.milliseconds = milliseconds
            self.observedAt = observedAt
            self.isPlaying = isPlaying
        }

        init?(key: Key, seconds: TimeInterval, observedAt: Date, isPlaying: Bool) {
            guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 2000 else { return nil }
            self.init(key: key, milliseconds: Int(seconds * 1000), observedAt: observedAt, isPlaying: isPlaying)
        }

        func position(at date: Date) -> Int {
            let elapsed = date.timeIntervalSince(observedAt) * 1000
            guard isPlaying, elapsed.isFinite, elapsed > 0, elapsed < Double(Int.max / 2) else { return milliseconds }
            let (position, overflow) = milliseconds.addingReportingOverflow(Int(elapsed))
            return overflow ? Int.max : position
        }
    }

    static let interval: Duration = .milliseconds(250)

    /// 画面が開き始めてから一度確認し、動いている間だけ細かく位置を読む。
    static func refreshWhileVisible(isPlaying: Bool, read: @MainActor () -> Void) async {
        do {
            try await Task.sleep(for: interval)
            while !Task.isCancelled {
                read()
                guard isPlaying else { return }
                try await Task.sleep(for: interval)
            }
        } catch {
            return
        }
    }

    @ObservationIgnored private var sample: Sample?
    @ObservationIgnored private var nextRead: ContinuousClock.Instant?
    @ObservationIgnored private var commandUntil: ContinuousClock.Instant?
    private(set) var revision: UInt64 = 0
    private(set) var playheadRevision: UInt64 = 0

    static func isPositionJump(from predicted: Double, to actual: Int) -> Bool {
        abs(predicted - Double(actual)) >= 200
    }

    /// 取得に失敗した場合にも、次の問い合わせまで間を空ける。
    func beginRead(at now: ContinuousClock.Instant) -> Bool {
        guard nextRead.map({ now >= $0 }) ?? true else { return false }
        deferRead(until: now + Self.interval)
        return true
    }

    func deferRead(until time: ContinuousClock.Instant) {
        nextRead = max(nextRead ?? time, time)
    }

    func observe(_ value: Sample, at now: ContinuousClock.Instant) {
        if sample?.key == value.key, let until = commandUntil, now < until { return }
        deferRead(until: now + Self.interval)
        let needsUpdate = sample?.key != value.key || sample?.isPlaying != value.isPlaying
            || (!value.isPlaying && sample?.milliseconds != value.milliseconds)
        let jumped = sample.map {
            $0.key == value.key && $0.isPlaying && value.isPlaying
                && Self.isPositionJump(from: Double($0.position(at: value.observedAt)), to: value.milliseconds)
        } ?? false
        commandUntil = nil
        sample = value
        if needsUpdate { invalidateDisplay() }
        if needsUpdate || jumped { playheadRevision &+= 1 }
    }

    /// シークや一時停止直後は、MusicKit 側が追いつくまで操作した値を使う。
    func applyCommand(_ value: Sample, at now: ContinuousClock.Instant) {
        sample = value
        commandUntil = now + Self.interval
        deferRead(until: now + Self.interval)
        invalidateDisplay()
        playheadRevision &+= 1
    }

    func clear() {
        guard sample != nil else { return }
        sample = nil
        commandUntil = nil
        invalidateDisplay()
        playheadRevision &+= 1
    }

    func invalidateDisplay() { revision &+= 1 }

    func sample(for key: Key) -> Sample? {
        _ = revision
        return sample?.key == key ? sample : nil
    }
}
