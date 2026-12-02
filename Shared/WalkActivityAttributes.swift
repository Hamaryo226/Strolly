import ActivityKit
import Foundation

/// 曲を聴きながら歩いている間のライブアクティビティ（ロック画面・Dynamic Island）。アプリとウィジェットの両方で使う。
/// 今の曲と、今日記録した曲数・歩いた距離を出す。ジャケットは App Group の共有フォルダの画像（`WidgetData.artworkFile`）を読む
struct WalkActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String?
        var artist: String?
        var isPlaying: Bool
        var todaySongs: Int
        var todayMeters: Double
        /// 以前の版が使っていた固定ファイル名のジャケットを引き継ぐために残す。
        var artworkVersion: Int
        var artworkFile: String?

        var distanceText: String {
            WidgetData.distanceText(meters: todayMeters)
        }
    }

    /// 始めた時刻（歩いている時間を出す）
    var startedAt: Date
}
