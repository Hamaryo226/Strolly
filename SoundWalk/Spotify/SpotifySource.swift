import Foundation
import SoundWalkCore

/// currently-playing を一定間隔でポーリングし、MusicSource のストリームとして流す。
///
/// 通信エラー時は何も流さない（＝観測の空白）。「何も再生していない（204）」とは区別する。
/// 空白の扱いは PlaybackTracker 側が maxUnverifiedGap で判断する。
struct SpotifySource: MusicSource {
    let client: SpotifyAPIClient
    var interval: TimeInterval = SpotifyConfig.pollInterval

    func snapshots() -> AsyncStream<PlaybackSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                polling: while !Task.isCancelled {
                    var wait = interval
                    do {
                        let snapshot = try await client.currentlyPlaying()
                        continuation.yield(snapshot)
                    } catch SpotifyAPIError.rateLimited(let retryAfter) {
                        wait = max(retryAfter, interval)
                    } catch SpotifyAPIError.notAuthorized {
                        break polling  // 再ログインが必要。ストリームを終了してUIに知らせる
                    } catch SpotifyAPIError.forbidden {
                        break polling  // 開発者アプリと別アカウントのトークン。同上
                    } catch {
                        // 圏外・タイムアウト等。次の周期で再試行
                    }
                    try? await Task.sleep(for: .seconds(wait))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
