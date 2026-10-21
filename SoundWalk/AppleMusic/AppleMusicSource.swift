import Foundation
import MediaPlayer
import SoundWalkCore
import UIKit

/// Apple Music で鳴っている曲（アプリの中のプレイヤーか、iPhone の「ミュージック」アプリ）を一定間隔で読み、
/// MusicSource のストリームとして流す（どちらを読むかは `AppleMusicCatalog.snapshot`）。
///
/// 再生状態は iPhone の中で読める（`ApplicationMusicPlayer`・`MPMusicPlayerController.systemMusicPlayer`）ので、通信は要らず、
/// 再生位置もずれない（不確かさ0）。Spotify と同じく、記録は位置情報で動き続けているあいだに読む。
/// ジャケットは Apple Music のカタログ（MusicKit）から画像の URL を読む。読めない（MusicKit を使えない・
/// ライブラリだけの曲）ときは、ミュージックアプリが持っている画像を書き出して、その場所を使う
struct AppleMusicSource: MusicSource {
    /// 読む間隔（秒）。iPhone の中で読むだけなので短くてよい
    var interval: TimeInterval = 2

    func snapshots() -> AsyncStream<PlaybackSnapshot> {
        AsyncStream { continuation in
            let task = Task { @MainActor in
                while !Task.isCancelled {
                    continuation.yield(await AppleMusicCatalog.shared.snapshot())
                    try? await Task.sleep(for: .seconds(interval))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
