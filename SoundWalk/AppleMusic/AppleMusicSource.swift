import Foundation
import SoundWalkCore
import UIKit

/// アプリの中のプレイヤー（`ApplicationMusicPlayer`）で鳴っている曲を一定間隔で読み、MusicSource のストリームとして流す。
/// ミュージックアプリで鳴っている曲は読まない（`AppleMusicCatalog.snapshot`）。
///
/// 再生状態は iPhone の中で読めるので、通信は要らず、再生位置もずれない（不確かさ0）。
/// 記録は位置情報で動き続けているあいだに読む。ジャケットは Apple Music のカタログ（MusicKit）から画像の URL を読む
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
