import Foundation
import SoundWalkCore
import SwiftData
import UIKit
import WidgetKit

/// ウィジェットとライブアクティビティに今日の記録と再生中の曲を渡す。
@MainActor
enum WidgetBridge {
    private static var container: ModelContainer?
    private static var totals: WidgetDayTotals?
    /// nil は全体を再集計する。空集合は更新待ちなし。
    private static var pendingPlayIDs: Set<UUID>? = []
    private static var totalsTask: Task<Void, Never>?
    private static var last: WidgetData?
    private static var didPublish = false
    private static var currentTrack: TrackInfo?
    private static var isPlaying: Bool?
    private static var artworkURL: URL?
    private static var artworkFile: String?
    private static var artworkTask: Task<Void, Never>?
    private static let publicationQueue = DispatchQueue(label: "soundwalk.widget-publication", qos: .utility)
    private static let timeline = WidgetTimelineRefresh {
        // 直前のデータ書き込みと同じ列に入れ、WidgetKit が古い内容を読まないようにする。
        publicationQueue.async {
            Task { @MainActor in WidgetCenter.shared.reloadTimelines(ofKind: WidgetData.kind) }
        }
    }

    static func configure(container: ModelContainer) {
        self.container = container
    }

    static func update(nowPlaying: NowPlaying?) {
        if let track = nowPlaying?.track {
            currentTrack = track
            loadArtwork(track.artworkURL)
        }
        isPlaying = nowPlaying?.isPlaying ?? false
        if totals?.day == Calendar.current.dateInterval(of: .day, for: Date()), totals != nil {
            publish()
        } else if totalsTask == nil {
            refreshCounts()
        }
    }

    static func refreshCountsIfNeeded() {
        if totalsTask == nil, totals?.day != Calendar.current.dateInterval(of: .day, for: Date()) { refreshCounts() }
    }

    /// 記録の追加・補正・削除の通知をまとめ、曲を切り替えるたびには集計しない。
    static func refreshCounts(changing ids: Set<UUID>? = nil) {
        guard let container, ids?.isEmpty != true else { return }
        if let ids { pendingPlayIDs?.formUnion(ids) }
        else { pendingPlayIDs = nil }
        guard totalsTask == nil else { return }
        totalsTask = Task(priority: .utility) {
            defer { totalsTask = nil }
            while pendingPlayIDs?.isEmpty != true {
                guard let day = Calendar.current.dateInterval(of: .day, for: Date()) else { return }
                let ids = totals?.day == day ? pendingPlayIDs : nil
                pendingPlayIDs = []
                let deletions = RecordChanges.shared.deletions
                let readsPrevious = last == nil
                let (result, previous) = await Task.detached(priority: .utility) {
                    (try? WidgetDayTotals.read(day: day, ids: ids, in: container), readsPrevious ? WidgetData.load() : nil)
                }.value
                guard day == Calendar.current.dateInterval(of: .day, for: Date()),
                      deletions == RecordChanges.shared.deletions else {
                    pendingPlayIDs = nil
                    continue
                }
                guard let result else {
                    // 差分の取得に失敗したら、次の更新では全体を読み直す。
                    totals = nil
                    continue
                }
                if last == nil { last = previous }
                if let ids { totals?.update(ids, with: result) }
                else { totals = WidgetDayTotals(day: day, distances: result) }
                publish()
            }
        }
    }

    private static func publish() {
        let now = Date()
        guard let totals, totals.day == Calendar.current.dateInterval(of: .day, for: now) else {
            refreshCountsIfNeeded()
            return
        }
        let image = currentTrack == nil ? last?.artworkFile : artworkFile
        let data = WidgetData(updatedAt: now, todaySongs: totals.songs, todayMeters: totals.meters,
                              title: currentTrack?.title ?? last?.title, artist: currentTrack?.artist ?? last?.artist,
                              isPlaying: isPlaying ?? last?.isPlaying ?? false, artworkFile: image)
        if didPublish, let last, data.hasSamePlayback(as: last), data.hasSameSummary(as: last),
           Calendar.current.isDate(last.updatedAt, inSameDayAs: now) { return }
        let imageChanged = data.artworkFile != last?.artworkFile
        last = data
        didPublish = true
        publicationQueue.async {
            data.save()
            if imageChanged, let image = data.artworkFile, let folder = WidgetData.folder {
                WidgetArtworkStore(folder: folder).prune(keeping: image)
            }
        }
        timeline.update(data, awaitingArtwork: artworkTask != nil)
        WalkActivity.update(data)
    }

    private static func loadArtwork(_ url: URL?) {
        let source = url.map { ArtworkCache.sized($0, pixels: 240) }
        if source == artworkURL, source == nil || artworkFile != nil || artworkTask != nil { return }
        artworkURL = source
        artworkTask?.cancel()
        artworkTask = nil
        artworkFile = nil
        guard let source else { return }
        artworkTask = Task(priority: .utility) {
            var file = await Self.artworkFile(for: source)
            guard !Task.isCancelled, artworkURL == source else { return }
            if file == nil {
                let image = await ArtworkCache.shared.image(source, pixels: 240)
                guard !Task.isCancelled, artworkURL == source else { return }
                if let image { file = await Self.artworkFile(for: source, writing: image) }
            }
            guard !Task.isCancelled, artworkURL == source else {
                if file != nil {
                    publicationQueue.async {
                        if let folder = WidgetData.folder {
                            WidgetArtworkStore(folder: folder).prune(keeping: WidgetData.load()?.artworkFile)
                        }
                    }
                }
                return
            }
            artworkTask = nil
            artworkFile = file
            publish()
        }
    }

    private static func artworkFile(for source: URL, writing image: UIImage? = nil) async -> String? {
        await withCheckedContinuation { continuation in
            publicationQueue.async {
                guard let folder = WidgetData.folder else {
                    continuation.resume(returning: nil)
                    return
                }
                let store = WidgetArtworkStore(folder: folder)
                if let image { continuation.resume(returning: store.write(image, for: source)) }
                else { continuation.resume(returning: store.cachedFile(for: source)) }
            }
        }
    }
}
