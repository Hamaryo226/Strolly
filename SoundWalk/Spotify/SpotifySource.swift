import Foundation
import SoundWalkCore

/// currently-playing を一定間隔でポーリングし、MusicSource のストリームとして流す。
///
/// 通信エラー時は何も流さない（＝観測の空白）。「何も再生していない（204）」とは区別する。
/// 空白の扱いは PlaybackTracker 側が maxUnverifiedGap で判断する。
struct SpotifySource: MusicSource {
    let client: SpotifyAPIClient
    var interval: TimeInterval = SpotifyConfig.pollInterval
    var pacer: SpotifyPollPacer = .shared

    func snapshots() -> AsyncStream<PlaybackSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                polling: while !Task.isCancelled {
                    // 画面に出ている間は短い間隔で取り、Spotify 側の操作をすぐ反映する
                    var wait = pacer.isForeground ? SpotifyConfig.foregroundPollInterval : interval
                    do {
                        let snapshot = try await client.currentlyPlaying()
                        continuation.yield(snapshot)
                        // 曲が終わるころには、間隔を待たずに取り直す（次の曲への切り替わりをすぐ拾う）
                        if snapshot.isPlaying, case .track(let track)? = snapshot.content {
                            let remaining = Double(track.durationMs - snapshot.progressMs) / 1000
                            if remaining > 0 { wait = min(wait, max(remaining + 0.8, 1)) }
                        }
                    } catch SpotifyAPIError.rateLimited(let retryAfter) {
                        wait = max(retryAfter, interval)
                    } catch SpotifyAPIError.notAuthorized {
                        break polling  // 再ログインが必要。ストリームを終了してUIに知らせる
                    } catch SpotifyAPIError.forbidden {
                        break polling  // 開発者アプリと別アカウントのトークン。同上
                    } catch {
                        // 圏外・タイムアウト等。次の周期で再試行
                    }
                    await pacer.sleep(seconds: wait)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// 取得の間隔の切り替え。前面にいるか（短い間隔にする）と、すぐに取り直したいとき（前面に戻った・操作した）を伝える
final class SpotifyPollPacer: @unchecked Sendable {
    static let shared = SpotifyPollPacer()

    private let lock = NSLock()
    private var foreground = false
    private var generation = 0

    var isForeground: Bool { lock.withLock { foreground } }

    func setForeground(_ value: Bool) {
        let becameForeground = lock.withLock {
            defer { foreground = value }
            return value && !foreground
        }
        if becameForeground { pollNow() }
    }

    /// 待っている取得を切り上げて、すぐに取り直す
    func pollNow() {
        lock.withLock { generation += 1 }
    }

    /// seconds だけ待つ。途中で pollNow() されたり前面に戻ったりしたら、すぐ戻る
    func sleep(seconds: TimeInterval) async {
        let start = lock.withLock { generation }
        let deadline = Date().addingTimeInterval(seconds)
        while !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            if lock.withLock({ generation }) != start { return }
        }
    }
}
