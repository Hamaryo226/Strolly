import Foundation
import SoundWalkCore
import SwiftData
import UIKit
import WidgetKit

/// ウィジェットに今日の様子を渡す（`WidgetData`）。
/// ウィジェットを描き直してもらえる回数は1日に限りがあるので、曲が変わったとき・再生と一時停止を切り替えたときでも、
/// 描き直しは10分に1回まで（再生・一時停止の切り替えだけは、ボタンの見た目のためにすぐ）
@MainActor
enum WidgetBridge {
    private static var last: WidgetData?
    private static var lastReloadAt = Date.distantPast
    private static var lastArtworkURL: URL?

    static func update(context: ModelContext, nowPlaying: NowPlaying?) {
        let start = Calendar.current.startOfDay(for: Date())
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start }))) ?? []
        var data = WidgetData(updatedAt: Date(), todaySongs: plays.count,
                              todayMeters: plays.compactMap(\.distanceMeters).reduce(0, +),
                              title: nowPlaying?.track.title ?? last?.title,
                              artist: nowPlaying?.track.artist ?? last?.artist,
                              isPlaying: nowPlaying?.isPlaying ?? false,
                              artworkFile: last?.artworkFile)
        if let url = nowPlaying?.track.artworkURL, url != lastArtworkURL {
            lastArtworkURL = url
            saveArtwork(url)
            data.artworkFile = "artwork.jpg"
        }
        guard data.withoutTime != last?.withoutTime else { return }
        let toggledPlayback = data.isPlaying != last?.isPlaying
        last = data
        data.save()
        WalkActivity.update(data)
        guard toggledPlayback || Date().timeIntervalSince(lastReloadAt) > 600 else { return }
        lastReloadAt = Date()
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetData.kind)
    }

    /// 曲を記録し終えたとき（今の曲はそのままで、今日の数だけ新しくする）
    static func refreshCounts(context: ModelContext) {
        guard let last else {
            update(context: context, nowPlaying: nil)
            return
        }
        let start = Calendar.current.startOfDay(for: Date())
        let processed = TrackPlayStatus.processed.rawValue
        let plays = (try? context.fetch(FetchDescriptor<TrackPlayRecord>(
            predicate: #Predicate { $0.statusRaw == processed && $0.observedAt >= start }))) ?? []
        var data = last
        data.updatedAt = Date()
        data.todaySongs = plays.count
        data.todayMeters = plays.compactMap(\.distanceMeters).reduce(0, +)
        guard data.withoutTime != last.withoutTime else { return }
        self.last = data
        data.save()
        WalkActivity.update(data)
        guard Date().timeIntervalSince(lastReloadAt) > 600 else { return }
        lastReloadAt = Date()
        WidgetCenter.shared.reloadTimelines(ofKind: WidgetData.kind)
    }

    /// ジャケットを小さくして共有フォルダに置く（ウィジェットは通信して画像を読めない）
    private static func saveArtwork(_ url: URL) {
        Task {
            guard let image = await ArtworkCache.shared.image(url, pixels: 240),
                  let jpeg = image.jpegData(compressionQuality: 0.85),
                  let file = WidgetData.folder?.appendingPathComponent("artwork.jpg") else { return }
            try? jpeg.write(to: file, options: .atomic)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetData.kind)
            WalkActivity.artworkChanged()
        }
    }
}

private extension WidgetData {
    /// 比べるときは時刻を除く
    var withoutTime: WidgetData {
        var copy = self
        copy.updatedAt = .distantPast
        return copy
    }
}
