import SwiftUI

/// 曲・アルバムを長押ししたときのリスト（ホーム・検索・すべて表示・アーティストのページ）。
/// 曲は「次に再生・あとに再生・ライブラリに追加・ステーションを作成・共有」、
/// アルバムは「次に再生・あとに再生（アルバムの全部の曲をアルバムの順に入れる）・ライブラリに追加・共有」。
/// 「次に再生」は、先に「次に再生」に入れたものから順に鳴る（`AppleMusicCatalog.enqueue`）
extension View {
    /// ホームなどの項目（曲・アルバムのときだけ。ほかの種類は何も付けない）
    @ViewBuilder
    func musicItemContextMenu(_ item: MusicShelfItem) -> some View {
        switch item.kind {
        case .song:
            contextMenu {
                SongMenuItems(songID: item.id,
                              share: MusicShareItem(kind: .song, title: item.title, subtitle: item.subtitle,
                                                    artworkURL: item.artwork?.url(width: 1200, height: 1200),
                                                    url: MusicLinks.trackURL(item.id), trackID: item.id),
                              continuesWithSimilarSongs: item.continuesWithSimilarSongs == true)
            }
        case .album where item.albumTrackID == nil:
            contextMenu {
                AlbumMenuItems(item: item)
            }
        default:
            self
        }
    }

    /// アルバム（アーティストのページの作品の並びなど）
    func albumContextMenu(id: String, name: String, artist: String?, artworkURL: URL?, inLibrary: Bool) -> some View {
        contextMenu {
            AlbumMenuItems(albumID: id, inLibrary: inLibrary, share: MusicShareItem(kind: .album, title: name, subtitle: artist,
                                                              artworkURL: artworkURL, url: MusicLinks.albumURL(albumID: id, trackID: nil)))
        }
    }

    /// 曲（カタログの ID）
    func songContextMenu(id: String, share: MusicShareItem) -> some View {
        contextMenu { SongMenuItems(songID: id, share: share) }
    }
}

/// 長押しの操作（結果は画面の上の知らせで出す）
@MainActor
private enum ItemMenuActions {
    /// お気に入りやプレイリストを読まない、操作だけに使うもの
    static let tracks = TrackActions()

    static func run(_ done: String, _ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
                TopBanner.shared.done(done)
            } catch {
                TopBanner.shared.report(error)
            }
        }
    }
}

/// 曲の長押しのリスト
private struct SongMenuItems: View {
    let songID: String
    let share: MusicShareItem
    var continuesWithSimilarSongs = false
    @Environment(AppModel.self) private var model

    var body: some View {
        let actions = ItemMenuActions.tracks
        Section {
            if continuesWithSimilarSongs {
                Button("この曲からおすすめを再生", systemImage: "play.fill") {
                    Task {
                        do { try await model.playRecommendedSong(id: songID) }
                        catch { TopBanner.shared.report(error) }
                    }
                }
                .accessibilityIdentifier("music.action.playRecommendations")
            }
            Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") { actions.perform(.playNext, trackID: songID) }
            Button("あとに再生", systemImage: "text.line.last.and.arrowtriangle.forward") { actions.perform(.playLater, trackID: songID) }
        }
        Section {
            Button("ライブラリに追加", systemImage: "plus") { actions.perform(.addToLibrary, trackID: songID) }
            Button("ステーションを作成", systemImage: "dot.radiowaves.left.and.right") { actions.perform(.createStation, trackID: songID) }
            if share.url != nil {
                Button("共有", systemImage: "square.and.arrow.up") { MusicShareView.present(share) }
            }
        }
    }
}

/// アルバムの長押しのリスト。ライブラリの作品は手元の曲をキューに入れる。
private struct AlbumMenuItems: View {
    private let albumID: String
    private let inLibrary: Bool
    private let share: MusicShareItem

    init(item: MusicShelfItem) {
        albumID = item.id
        inLibrary = item.isFromLibrary == true
        share = MusicShareItem(kind: .album, title: item.title, subtitle: item.subtitle,
                               artworkURL: item.artwork?.url(width: 1200, height: 1200),
                               url: MusicLinks.albumURL(albumID: item.id, trackID: nil))
    }

    init(albumID: String, inLibrary: Bool, share: MusicShareItem) {
        self.albumID = albumID
        self.inLibrary = inLibrary
        self.share = share
    }

    var body: some View {
        Section {
            Button("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward") {
                ItemMenuActions.run("アルバムを次に再生します") {
                    try await AppleMusicCatalog.shared.enqueueAlbum(id: albumID, inLibrary: inLibrary, next: true)
                }
            }
            Button("あとに再生", systemImage: "text.line.last.and.arrowtriangle.forward") {
                ItemMenuActions.run("アルバムをあとで再生します") {
                    try await AppleMusicCatalog.shared.enqueueAlbum(id: albumID, inLibrary: inLibrary, next: false)
                }
            }
        }
        Section {
            if MusicLinks.isCatalogID(albumID) {
                Button("ライブラリに追加", systemImage: "plus") {
                    ItemMenuActions.run("ライブラリに追加しました") { try await AppleMusicCatalog.shared.addAlbumToLibrary(id: albumID) }
                }
            }
            if share.url != nil {
                Button("共有", systemImage: "square.and.arrow.up") { MusicShareView.present(share) }
            }
        }
    }
}
