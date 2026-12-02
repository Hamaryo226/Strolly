import Foundation
import SoundWalkCore

/// 位置が疎なときにも曲の途中のルートをたどれるよう、1/4・1/2・3/4で位置を取り直す。
@MainActor
final class RecordingCheckpoints {
    private static let fractions = [0.25, 0.5, 0.75]
    // 再生位置の計測の揺れだけで同じタイマーを取り直さない。
    private static let unchangedDeadline = Duration.milliseconds(-150)...Duration.milliseconds(150)

    private let refreshFix: () -> Void
    private var playID: UUID?
    private var next = 0
    private var pending: (index: Int, deadline: ContinuousClock.Instant, task: Task<Void, Never>)?

    init(refreshFix: @escaping () -> Void) {
        self.refreshFix = refreshFix
    }

    func update(after snapshot: PlaybackSnapshot, nowPlaying: NowPlaying?) {
        guard snapshot.isPlaying, let nowPlaying, nowPlaying.isEligible,
              let durationMs = snapshot.track?.durationMs, durationMs > 0 else {
            cancel()
            return
        }
        if playID != nowPlaying.playID {
            reset()
            playID = nowPlaying.playID
        }
        let duration = Double(durationMs) / 1000
        let position = Double(snapshot.progressMs) / 1000 + Date().timeIntervalSince(snapshot.observedAt)
        guard position.isFinite else {
            cancel()
            return
        }
        // 取得が途切れ、すでに15秒以上過ぎた区切りは飛ばす。
        while next < Self.fractions.count, Self.fractions[next] * duration < position - 15 {
            next += 1
        }
        guard next < Self.fractions.count else {
            cancel()
            return
        }

        let index = next
        let deadline = ContinuousClock.now + .seconds(max(0, Self.fractions[index] * duration - position))
        if let pending, pending.index == index,
           Self.unchangedDeadline.contains(pending.deadline.duration(to: deadline)) { return }
        cancel()
        let expectedPlay = nowPlaying.playID
        let task = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) }
            catch { return }
            guard !Task.isCancelled, let self, self.playID == expectedPlay, self.next == index else { return }
            self.pending = nil
            self.next += 1
            self.refreshFix()
        }
        pending = (index, deadline, task)
    }

    func reset() {
        cancel()
        playID = nil
        next = 0
    }

    private func cancel() {
        pending?.task.cancel()
        pending = nil
    }
}
