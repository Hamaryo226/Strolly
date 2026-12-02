import Foundation
import MusicKit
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
        /// 鳴らせる曲か（発売前のアルバムのまだ出ていない曲は鳴らせない。一覧では薄く「Track 1」のように出す）
        var isPlayable = true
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
    /// まだ発売されていない（近日リリース）
    var isUpcoming = false
    /// ライブラリの画像は MusicKit の ArtworkImage で描く。
    var libraryArtwork: MusicKit.Artwork? = nil
    var isFromLibrary = false
    /// Library tracks and imported singles must keep their MusicKit playback items with the open page.
    var playbackTracks: [MusicKit.Track]? = nil

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
}

/// アルバムのページの下の段（`AppleMusicCatalog.albumShelves`）
struct AlbumShelves: Equatable {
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
    var albums: [AlbumSummary]?
    /// ジャンル（「i」のシートに出す）
    var genres: [String] = []
    /// 紹介文（「i」のシートに出す。ないアーティストも多い）
    var notes: String? = nil
    /// Apple Music が写真ごとに決めている背景の色（sRGB の 0〜1）。ページの背景の色に使う
    var artworkBackground: [Double]? = nil
    var libraryArtwork: MusicKit.Artwork? = nil
    let albumSession = UUID()
    var albumRevision = 0
    var albumContinuation: ArtistAlbumContinuation? = nil
}

struct ArtistAlbumContinuation: Sendable, Equatable {
    let id = UUID()
    let load: @MainActor @Sendable () async throws -> ArtistAlbumBatch

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct ArtistAlbumBatch: Sendable {
    let albums: [AlbumSummary]
    let continuation: ArtistAlbumContinuation?
}

/// アーティストのページに並べる作品（中身は開いたときに読む）
struct AlbumSummary: Sendable, Equatable, Identifiable, Hashable {
    let id: String
    let name: String
    let kind: MusicAlbum.Kind
    let releaseDate: String?
    let artworkURL: URL?
    var totalTracks: Int?
    /// 歌詞に露骨な表現を含む（名前の横に「E」の印）
    var isExplicit = false
    /// 参加作品では、ページを開いているアーティストではなく作品のアーティストを添える
    var artistName: String? = nil
    var libraryArtwork: MusicKit.Artwork? = nil
    var isFromLibrary = false

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
}

/// アーティストの人気の曲（曲と、入っている作品の発売年）
struct TopTrack: Sendable, Equatable, Identifiable {
    let track: TrackInfo
    let year: String?
    /// 歌詞に露骨な表現を含む（曲名の横に「E」の印）
    var isExplicit = false
    var id: String { track.id }
}

/// プレイヤーの操作
enum PlayerCommand {
    case next, previous, play, pause
    /// 曲の中の位置（ミリ秒）へ移る
    case seek(ms: Int)
}
