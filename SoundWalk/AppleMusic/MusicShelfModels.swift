import Foundation
import MusicKit

/// ミュージックのタブ（ホーム・検索・プレイリスト）に並べる1つの項目
struct MusicShelfItem: Identifiable, Hashable, Codable, Sendable {
    enum Kind: Hashable, Codable, Sendable {
        case album, playlist, station, artist, song
    }

    let id: String
    let kind: Kind
    let title: String
    var subtitle: String?
    /// ライブラリの項目の画像は musicKit:// の URL なので、MusicKit の `ArtworkImage` で描く
    let artwork: MusicKit.Artwork?
    /// 新着のいちばん上の横長のカードにだけ使う: 種類の代わりの見出し（「ニューシングル」「更新プレイリスト」）
    var heroLabel: String?
    /// 絵の上に重ねる短い紹介文（Apple Music が書いたもの）
    var note: String?
    /// 横長の特集の絵（Apple Music が用意していれば。なければジャケットを横長に切り抜く）
    var wideArtworkURL: URL?
    /// ドルビーアトモスの空間オーディオがあるか（前に覚えたホームにはない項目なので、省けるよう nil も許す）
    var isSpatial: Bool?
    /// 推薦棚からの再生では、この曲を基準にした続きもキューへ追加する。
    var continuesWithSimilarSongs: Bool?
    /// 検索で同じ名前の曲を見分けるために出す。
    var albumTitle: String?
    /// ライブラリの ID は数字だけで返ることもあるため、取得元を持ち回る。
    var isFromLibrary: Bool?
    /// 履歴でアルバムIDを取得できないときに、収録曲からアルバムを開く。
    var albumTrackID: String?
    func withSimilarContinuation() -> Self {
        var item = self
        if kind == .song { item.continuesWithSimilarSongs = true }
        return item
    }

    /// 種類の名前（検索の結果で「曲 · アーティスト名」のように出す）
    var kindLabel: String {
        switch kind {
        case .album: return "アルバム"
        case .playlist: return "プレイリスト"
        case .station: return "ステーション"
        case .artist: return "アーティスト"
        case .song: return "曲"
        }
    }

    /// 検索の結果の2行目（ミュージックアプリと同じく、種類 · 作った人）
    var searchSubtitle: String {
        var parts = [kindLabel]
        if let subtitle, !subtitle.isEmpty, subtitle != kindLabel { parts.append(subtitle) }
        if let albumTitle, !albumTitle.isEmpty, albumTitle != title, !parts.contains(albumTitle) { parts.append(albumTitle) }
        return parts.joined(separator: " · ")
    }
}

/// ホームの1段（「トップピック」・「最近再生した項目」・おすすめの1つ・プレイリスト）
struct MusicHomeSection: Identifiable, Hashable, Codable, Sendable {
    static let cityChartsID = "city-charts"

    enum Style: Hashable, Codable, Sendable {
        /// 横に送れる正方形のジャケットの並び
        case shelf
        /// 大きなカード（ジャケットの下に、ジャケットの色の帯で名前を出す。ホームのいちばん上の「トップピック」）
        case large
        /// 順位付きの曲の一覧（ジャンルのページの人気の曲）
        case chart
        /// 画面の幅いっぱいの横長のカードを横に送る（ミュージックアプリの「新着」のいちばん上。
        /// 上に種類・名前・作った人、その下に大きな絵）
        case hero
        /// 順位なしの曲の一覧（4曲ずつの列を横に送る。新着の「ベストニューソング」「注目ソング」）
        case songs
        /// ジャケットを2段に並べて横に送る（新着の「最新リリース」）
        case grid
    }

    enum Personal: String {
        case albums = "personal-mix"
        case newReleases = "personal-new"
        case discovery = "personal-discovery"
        case rediscovery = "personal-rediscovery"
        case artists = "personal-artists"

        func section(items: [MusicShelfItem], style: Style = .shelf) -> MusicHomeSection {
            let title = switch self {
            case .albums: "おすすめのアルバム"
            case .newReleases: "おすすめの新曲"
            case .discovery: "まだ聴いていない曲"
            case .rediscovery: "久しぶりに聴く曲"
            case .artists: "おすすめのアーティスト"
            }
            return MusicHomeSection(id: rawValue, title: title, items: items, style: style)
        }
    }

    let id: String
    let title: String
    let items: [MusicShelfItem]
    var style: Style = .shelf

    static func addingApplePlaylists(to sections: [Self], catalogItems: [MusicShelfItem] = []) -> [Self] {
        let id = "apple-playlists"
        guard !sections.contains(where: { $0.id == id }) else { return sections }
        let knownItems = sections.filter { $0.id != "library-playlists" && !$0.id.contains("city") }.flatMap(\.items)
        var seen = Set<String>()
        let playlists = (knownItems + catalogItems).filter { item in
            item.kind == .playlist && item.subtitle?.hasPrefix("Apple Music") == true && seen.insert(item.id).inserted
        }.prefix(16)
        guard !playlists.isEmpty else { return sections }
        return [Self(id: id, title: "Apple Musicのプレイリスト", items: Array(playlists))] + sections
    }

}
