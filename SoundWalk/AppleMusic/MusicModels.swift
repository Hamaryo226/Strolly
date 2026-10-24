import Foundation
import SoundWalkCore

/// アルバム（シングル・コンピレーションも）のページに出すもの
struct MusicAlbum: Sendable, Equatable {
    enum Kind: String, Sendable { case album, single, compilation }

    struct Track: Sendable, Equatable, Identifiable {
        let id: String
        let title: String
        let artist: String
        /// 曲のアーティスト（名前と ID。アーティストのページへ移るのに使う）
        var artists: [ArtistRef] = []
        let durationMs: Int
        let number: Int
        let disc: Int
    }

    let id: String
    let name: String
    let artist: String
    /// アルバムのアーティスト（名前と ID）
    var artists: [ArtistRef] = []
    let kind: Kind
    /// "2024"・"2024-05"・"2024-05-01" のどれか
    let releaseDate: String?
    let artworkURL: URL?
    let tracks: [Track]
    /// ミュージックでアルバムを開くリンク
    var webURL: URL? = nil
    /// 対応している音の形式の印（Dolby Atmos・ロスレスなど）
    var audioBadges: [AudioBadge] = []
    /// ジャンル（「R&B／ソウル」など。「ミュージック」は除く）
    var genre: String? = nil
    /// アルバムの紹介文（Apple Music の編集部が書いたもの。ない作品も多い）
    var notes: String? = nil
    /// 「℗ 〇〇」の権利の表記
    var copyright: String? = nil
    /// Apple Digital Master（高い音質で作られた作品の印）
    var isAppleDigitalMaster = false
    /// ジャケットの背景の色（Apple Music が作品ごとに決めている色。赤・緑・青の 0〜1）。ページの背景の色の元にする
    var artworkBackground: [Double]? = nil

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
    var hasManyDiscs: Bool { Set(tracks.map(\.disc)).count > 1 }
}

/// アルバムのページの下の段（`AppleMusicCatalog.albumShelves`）
struct AlbumShelves {
    var moreByArtist: [MusicShelfItem] = []
    var appearsOn: [MusicShelfItem] = []
    var related: [MusicShelfItem] = []
}

/// アーティスト（名前と ID）
struct ArtistRef: Sendable, Equatable, Hashable, Identifiable {
    let id: String
    let name: String
}

/// アーティストのページの中身。人気の曲・作品は読めなければ nil
struct ArtistPageContent: Sendable, Equatable {
    let id: String
    let name: String
    let imageURL: URL?
    let topTracks: [TopTrack]?
    let albums: [AlbumSummary]?
}

/// アーティストのページに並べる作品（中身は開いたときに読む）
struct AlbumSummary: Sendable, Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let kind: MusicAlbum.Kind
    let releaseDate: String?
    let artworkURL: URL?
    var totalTracks: Int?

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
}

/// アーティストの人気の曲（曲と、入っている作品の発売年）
struct TopTrack: Sendable, Equatable, Identifiable {
    let track: TrackInfo
    let year: String?
    var id: String { track.id }
}

/// プレイヤーの操作
enum PlayerCommand {
    case next, previous, play, pause
    /// 曲の中の位置（ミリ秒）へ移る
    case seek(ms: Int)
}
