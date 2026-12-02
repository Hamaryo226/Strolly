import Foundation
import SoundWalkCore

/// アプリ専用プレイヤー（`ApplicationMusicPlayer`）から記録用の状態を読む。
/// SoundWalkで再生している曲と再生位置を使う。
///
/// 再生状態は iPhone の中で読めるので、通信は要らず、再生位置もずれない（不確かさ0）。
/// 記録は位置情報で動き続けているあいだに読む。ジャケットは Apple Music のカタログ（MusicKit）から画像の URL を読む
struct AppleMusicSource: MusicSource {
    /// 読む間隔（秒）。iPhone の中で読むだけなので短くてよい
    var interval: TimeInterval = 2

    @MainActor func snapshot() -> PlaybackSnapshot {
        AppleMusicCatalog.shared.snapshot()
    }
}
