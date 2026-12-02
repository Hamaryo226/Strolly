import Foundation

/// 曲名・ジャケット・今日の集計が続けて届くときは、WidgetKit への更新依頼をまとめる。
@MainActor
final class WidgetTimelineRefresh {
    private enum RefreshReason { case artwork, summary }

    private let artworkWait: Duration
    private let summaryInterval: Duration
    private let reload: @MainActor () -> Void
    private var pending: (reason: RefreshReason, task: Task<Void, Never>)?
    private var lastReloadAt: ContinuousClock.Instant?
    private var lastRequested: WidgetData?
    private var latest: WidgetData?

    init(artworkWait: Duration = .milliseconds(400), summaryInterval: Duration = .seconds(600),
         reload: @escaping @MainActor () -> Void) {
        self.artworkWait = artworkWait
        self.summaryInterval = summaryInterval
        self.reload = reload
    }

    func update(_ current: WidgetData, awaitingArtwork: Bool) {
        latest = current
        // 初回、再生・一時停止、日付変更はすぐ更新を依頼する。
        guard let lastRequested, let lastReloadAt, lastRequested.isPlaying == current.isPlaying,
              Calendar.current.isDate(lastRequested.updatedAt, inSameDayAs: current.updatedAt) else {
            reloadNow()
            return
        }
        let playbackChanged = !current.hasSamePlayback(as: lastRequested)
        let summaryChanged = !current.hasSameSummary(as: lastRequested)
        guard playbackChanged || summaryChanged else {
            cancelPending()
            return
        }
        let remaining = summaryInterval - lastReloadAt.duration(to: .now)
        if remaining <= .zero || (playbackChanged && !awaitingArtwork) {
            reloadNow()
        } else if playbackChanged {
            schedule(.artwork, after: min(artworkWait, remaining))
        } else {
            schedule(.summary, after: remaining)
        }
    }

    private func schedule(_ reason: RefreshReason, after delay: Duration) {
        // 同じ種類の変更が続いた場合は最初の期限を保つ。
        guard pending?.reason != reason else { return }
        cancelPending()
        pending = (reason, Task { [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.reloadNow()
        })
    }

    private func reloadNow() {
        cancelPending()
        lastRequested = latest
        lastReloadAt = .now
        reload()
    }

    private func cancelPending() {
        pending?.task.cancel()
        pending = nil
    }
}
