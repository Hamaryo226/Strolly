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
        /// ジャケットの画像を書き換えた回数（同じファイル名に書き直すので、変わったことを知らせて描き直してもらう）
        var artworkVersion: Int

        var distanceText: String {
            todayMeters >= 1000 ? String(format: "%.1fkm", todayMeters / 1000) : "\(Int(todayMeters))m"
        }
    }

    /// 始めた時刻（歩いている時間を出す）
    var startedAt: Date
}
