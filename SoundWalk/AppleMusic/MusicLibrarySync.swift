import Foundation
import MusicKit
import Observation

@MainActor
@Observable
final class MusicLibrarySync {
    static let shared = MusicLibrarySync()
    static let requestDeadline: Duration = .seconds(15)

    private(set) var revision: UInt64 = 0
    private(set) var playlistItems: [MusicShelfItem]?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var pendingChange: Task<Void, Never>?
    @ObservationIgnored private var needsRefreshOnActivation = false
    @ObservationIgnored private var loadedPlaylists: (stamp: MusicLibraryShelfFreshness.LoadStamp, items: [Playlist])?
    @ObservationIgnored private let playlistRequests = SharedMusicRequests<UInt64, [Playlist]>()
    @ObservationIgnored let favoriteRatings = MusicFavoriteRatings()

    private init() {}

    func setActive(_ active: Bool, returningFromBackground: Bool) {
        isActive = active
        if !active {
            if pendingChange != nil { needsRefreshOnActivation = true }
            pendingChange?.cancel()
            pendingChange = nil
        } else if returningFromBackground || needsRefreshOnActivation {
            refresh()
        }
    }

    /// まとめて届く通知を1回の更新にする。復帰時や手動更新は待たない。
    func libraryDidChange() {
        guard isActive else { needsRefreshOnActivation = true; return }
        // 最初の通知から数える。通知が続いても更新を先送りしない。
        guard pendingChange == nil else { return }
        pendingChange = Task {
            do { try await Task.sleep(for: .milliseconds(200)) }
            catch { return }
            refresh()
        }
    }

    func refresh() {
        needsRefreshOnActivation = false
        pendingChange?.cancel()
        pendingChange = nil
        playlistRequests.cancel { _ in true }
        favoriteRatings.invalidate()
        MusicPageCache.shared.cancelLibraryLoad()
        revision &+= 1
        AppleMusicCatalog.shared.playlistRequests.cancel { $0.key.inLibrary }
    }

    /// ライブラリ一覧と曲メニューで、同じ取得結果を共有する。
    func playlists() async throws -> [Playlist] {
        try Task.checkCancellation()
        guard AppleMusicCatalog.isAuthorized else { throw AppleMusicError.notAuthorized }
        let version = revision
        if let loadedPlaylists, loadedPlaylists.stamp.isFresh(revision: version, now: .now, freshFor: MusicPageCache.freshFor) {
            return loadedPlaylists.items
        }
        let items = try await playlistRequests.value(for: version) { [self] in
            let items = try await MusicRequestDeadline.run(after: Self.requestDeadline) {
                var request = MusicLibraryRequest<Playlist>()
                request.sort(by: \.libraryAddedDate, ascending: false)
                request.limit = 100
                return Array(try await request.response().items)
            }
            try Task.checkCancellation()
            guard revision == version else { throw CancellationError() }
            loadedPlaylists = (.init(revision: version, date: .now), items)
            let shelves = items.map { AppleMusicCatalog.shared.remember($0, inLibrary: true) }
            if playlistItems != shelves { playlistItems = shelves }
            return items
        }
        guard revision == version else { throw CancellationError() }
        return items
    }

    /// 棚を開いた時刻で延長せず、最後に Apple Music から取得できた時刻を使う。
    func playlistsLoadedAt(revision: UInt64) -> Date? {
        guard let stamp = loadedPlaylists?.stamp, stamp.revision == revision else { return nil }
        return stamp.date
    }

    func updatingPlaylists(in sections: [MusicHomeSection], inLibrary: Bool) -> [MusicHomeSection] {
        guard let playlistItems else { return sections }
        let id = "library-playlists"
        let oldIndex = sections.firstIndex { $0.id == id }
        if oldIndex == nil, playlistItems.isEmpty { return sections }
        var result = sections.filter { $0.id != id }
        guard !playlistItems.isEmpty else { return result }
        let defaultIndex = inLibrary ? (result.first?.id == "library-recent" ? 1 : 0) : result.count
        let index = oldIndex ?? defaultIndex
        let title = inLibrary ? "プレイリスト" : "ライブラリのプレイリスト"
        result.insert(MusicHomeSection(id: id, title: title, items: playlistItems), at: index)
        return result
    }
}
