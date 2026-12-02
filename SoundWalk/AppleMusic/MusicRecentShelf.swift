import Foundation
import MusicKit
import SoundWalkCore

/// 履歴の照合に使う名前は、項目を読み込んだときに一度だけ用意する。
struct MusicRecentShelf {
    static let sectionID = "recent"
    private static let oldSongSectionID = "personal-recent-songs"
    private static let limit = 40

    private struct AlbumName: Equatable, Sendable {
        let title: String
        let artist: String

        init?(_ item: MusicShelfItem) {
            guard item.kind == .album, let subtitle = item.subtitle else { return nil }
            title = MusicTextMatching.normalized(item.title)
            artist = MusicTextMatching.normalized(subtitle)
            guard !title.isEmpty, !artist.isEmpty else { return nil }
        }
    }

    struct Item: Equatable, Sendable {
        let value: MusicShelfItem
        private let name: AlbumName?

        init(_ value: MusicShelfItem) {
            self.value = value
            name = AlbumName(value)
        }

        static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

        fileprivate func matches(_ other: Self) -> Bool {
            let a = value, b = other.value
            guard a.kind == b.kind else { return false }
            if a.id == b.id && (a.isFromLibrary == true) == (b.isFromLibrary == true) { return true }
            guard a.kind == .album, a.albumTrackID != nil || b.albumTrackID != nil || a.isFromLibrary != b.isFromLibrary,
                  let name else { return false }
            return name == other.name
        }
    }

    let hasSections: Bool
    private let stored: [Item]
    private let remainingSections: [MusicHomeSection]
    private let recentIndex: Int

    init(_ sections: [MusicHomeSection]) {
        var remaining: [MusicHomeSection] = []
        var recent: [Item] = []
        var index: Int?
        for section in sections {
            if section.id == Self.sectionID || section.id == Self.oldSongSectionID {
                if index == nil { index = remaining.count }
                recent.append(contentsOf: section.items.lazy.map { item in
                    guard item.kind == .song else { return Item(item) }
                    return Item(Self.albumFromTrack(id: item.id, title: item.albumTitle ?? item.title, artist: item.subtitle,
                                                   artwork: item.artwork, artworkURL: item.wideArtworkURL,
                                                   inLibrary: item.isFromLibrary == true || !MusicLinks.isCatalogID(item.id)))
                })
            } else {
                remaining.append(section)
            }
        }
        hasSections = !sections.isEmpty
        stored = recent
        remainingSections = remaining
        recentIndex = index ?? (remaining.first?.id == "apple-playlists" ? 1 : 0)
    }

    func merging(_ incoming: [Item], preferNew: Bool = false) -> [MusicHomeSection] {
        let groups = preferNew ? [incoming, stored] : [stored, incoming]
        let items = Self.unique(groups.joined()).map(\.value)
        guard !items.isEmpty else { return remainingSections }
        var result = remainingSections
        result.insert(MusicHomeSection(id: Self.sectionID, title: "最近聴いた項目", items: items), at: recentIndex)
        return result
    }

    static func unique(_ items: some Sequence<Item>) -> [Item] {
        var result: [Item] = []
        for item in items {
            if let index = result.firstIndex(where: { $0.matches(item) }) {
                // 新しい位置を保ったまま、詳細を直接開ける項目に差し替える。
                if result[index].value.albumTrackID != nil && item.value.albumTrackID == nil { result[index] = item }
            } else if result.count < limit {
                // 表示上限を超えた項目も既存の仮表示を補完できる。リスト自体は上限の件数だけ持つ。
                result.append(item)
            }
        }
        return result
    }

    static func albumFromTrack(id: String, title: String, artist: String?, artwork: MusicKit.Artwork? = nil,
                               artworkURL: URL? = nil, inLibrary: Bool) -> MusicShelfItem {
        MusicShelfItem(id: "recent-album-of:\(id)", kind: .album, title: title, subtitle: artist, artwork: artwork,
                       wideArtworkURL: artworkURL, isFromLibrary: inLibrary ? true : nil, albumTrackID: id)
    }
}
