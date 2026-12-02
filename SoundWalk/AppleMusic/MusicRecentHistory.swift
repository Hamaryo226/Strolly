import Foundation
import MusicKit
import Observation
import SwiftData

@MainActor
@Observable
final class MusicRecentHistory {
    static let shared = MusicRecentHistory()
    private static let storageKey = "appleMusic.recentAppAlbums.v1"

    private var playedAlbums: [MusicRecentShelf.Item]
    @ObservationIgnored private let albumRequests = MusicRecentAlbumRequests()
    @ObservationIgnored private var recordedAlbums: [MusicRecentShelf.Item] = []
    @ObservationIgnored private var loadedDeletions: Int?
    @ObservationIgnored private var requestedDeletions: Int?
    private(set) var localAlbums: [MusicRecentShelf.Item]

    private init() {
        let saved = UserDefaults.standard.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([MusicShelfItem].self, from: $0) }
            .map { $0.map(MusicRecentShelf.Item.init) } ?? []
        playedAlbums = saved
        localAlbums = saved
    }

    /// 起動時に履歴を読み、記録が削除されたときだけ、保存済みの分を読み直す。
    func prepareRecordedAlbums() {
        let deletions = RecordChanges.shared.deletions
        guard let container = RecordStore.container, deletions != loadedDeletions, deletions != requestedDeletions else { return }
        requestedDeletions = deletions
        if loadedDeletions != nil {
            recordedAlbums = []
            publishLocalAlbums(playedAlbums)
        }
        Task(priority: .utility) {
            let albums = await Task.detached(priority: .utility) {
                let context = ModelContext(container)
                return ((try? LocalMusicHistory.recentAlbumPlays(in: context)) ?? [])
                    .map { play in
                        MusicRecentShelf.Item(MusicRecentShelf.albumFromTrack(
                            id: play.trackID, title: play.title, artist: play.artist,
                            artworkURL: play.artworkURL, inLibrary: !MusicLinks.isCatalogID(play.trackID)
                        ))
                    }
            }.value
            guard requestedDeletions == deletions else { return }
            requestedDeletions = nil
            guard deletions == RecordChanges.shared.deletions else { return }
            loadedDeletions = deletions
            recordedAlbums = albums
            publishLocalAlbums(MusicRecentShelf.unique([playedAlbums, albums].joined()))
        }
    }

    /// 位置を記録していないときも、アプリ内で実際に鳴った曲を履歴に残す。
    func record(_ song: Song) {
        let catalog = AppleMusicCatalog.shared
        let inLibrary = catalog.isLibraryHistorySong(song)
        let item = catalog.recentAlbumItem(for: song, inLibrary: inLibrary)
        save([MusicRecentShelf.Item(item)] + playedAlbums)
        guard let trackID = item.albumTrackID else { return }
        let key = MusicRecentAlbumRequests.Key(trackID: trackID, isFromLibrary: inLibrary)
        guard albumIndex(for: key) != nil else { return }

        albumRequests.enqueue(key) { [weak self] in
            guard let self, albumIndex(for: key) != nil else { return }
            guard let detailed = try? await MusicRequestDeadline.run(after: MusicLibrarySync.requestDeadline, {
                try await song.with([.albums], preferredSource: inLibrary ? .library : .catalog)
            }) else { return }
            let resolved = catalog.recentAlbumItem(for: detailed, inLibrary: inLibrary)
            // 待機中に取得元が変わった場合は、古い応答で現在の項目を置き換えない。
            guard resolved.albumTrackID == nil, let index = albumIndex(for: key) else { return }
            var updated = playedAlbums
            updated[index] = MusicRecentShelf.Item(resolved)
            save(updated)
        }
    }

    private func albumIndex(for key: MusicRecentAlbumRequests.Key) -> Int? {
        playedAlbums.firstIndex {
            $0.value.albumTrackID == key.trackID && ($0.value.isFromLibrary == true) == key.isFromLibrary
        }
    }

    private func save(_ items: [MusicRecentShelf.Item]) {
        let albums = MusicRecentShelf.unique(items)
        guard albums != playedAlbums else { return }
        playedAlbums = albums
        albumRequests.discardPending { albumIndex(for: $0) == nil }
        publishLocalAlbums(MusicRecentShelf.unique([albums, recordedAlbums].joined()))
        if let data = try? JSONEncoder().encode(albums.map(\.value)) { UserDefaults.standard.set(data, forKey: Self.storageKey) }
    }

    private func publishLocalAlbums(_ albums: [MusicRecentShelf.Item]) {
        guard localAlbums != albums else { return }
        localAlbums = albums
        MusicPageCache.shared.refreshHomeHistory()
    }
}

extension AppleMusicCatalog {
    func isLibraryHistorySong(_ song: Song) -> Bool {
        let id = song.id.rawValue
        if !MusicLinks.isCatalogID(id) || song.libraryAddedDate != nil || libraryTrackResources.contains(id) || playlistNavigationTracks.contains(id) {
            return true
        }
        if AppleMusicPlayback.shared.isLibraryTrack(id: id) {
            return true
        }
        return loadedPlaylistTrack(id: id, libraryOnly: true) != nil
    }

    func recentAlbumItem(for song: Song, inLibrary: Bool) -> MusicShelfItem {
        if let album = song.albums?.first(where: { $0.title == song.albumTitle }) ?? song.albums?.first {
            return recentAlbumItem(album, inLibrary: inLibrary || !MusicLinks.isCatalogID(album.id.rawValue))
        }
        return MusicRecentShelf.albumFromTrack(id: song.id.rawValue, title: song.albumTitle ?? song.title,
                                                artist: song.artistName, artwork: song.artwork, inLibrary: inLibrary)
    }

    /// Apple Musicの曲の履歴を、曲の順番を保ちながら実際の収録アルバムに変換する。
    func recentAlbums(for songs: [Song]) async -> [MusicShelfItem] {
        let ids = songs.filter { $0.albums == nil && !isLibraryHistorySong($0) }.map(\.id)
        var details: [MusicItemID: Song] = [:]
        if !ids.isEmpty {
            var request = MusicCatalogResourceRequest<Song>(matching: \.id, memberOf: ids)
            request.properties = [.albums]
            if let items = try? await request.response().items {
                details = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
        }
        return songs.map { recentAlbumItem(for: details[$0.id] ?? $0, inLibrary: isLibraryHistorySong($0)) }
    }
}
