import Foundation
import MediaPlayer
import MusicKit
import SoundWalkCore

/// 曲のテンポ（BPM）。プレイヤーの背景を拍に合わせて光らせ、流れる速さを変えるのに使う。
///
/// Apple Music の曲のテンポは公開されていないので、端末の中だけで決める（外へは何も送らない）:
/// 1. ライブラリの曲に BPM が入っていれば、それを使う（`MPMediaItem.beatsPerMinute`。曲名とアーティスト名で探す）
/// 2. なければ、ジャンルからおおよそのテンポにする（拍とはぴったり合わない）
struct SongTempo: Equatable, Sendable {
    let bpm: Double
    /// ライブラリに入っていた BPM か（false ならジャンルからの目安）
    let isExact: Bool

    static let fallback = SongTempo(bpm: 110, isExact: false)
}

@MainActor
final class SongTempoStore {
    static let shared = SongTempoStore()

    private var cache: [String: SongTempo] = [:]

    func tempo(for track: TrackInfo) async -> SongTempo {
        if let known = cache[track.id] { return known }
        let tempo = await lookUp(track)
        cache[track.id] = tempo
        return tempo
    }

    private func lookUp(_ track: TrackInfo) async -> SongTempo {
        let library = Self.libraryItem(title: track.title, artist: track.artist)
        if let bpm = library?.beatsPerMinute, bpm > 0 {
            return SongTempo(bpm: Self.normalized(Double(bpm)), isExact: true)
        }
        var genres: [String] = library?.genre.map { [$0] } ?? []
        if genres.isEmpty, MusicLinks.isCatalogID(track.id), AppleMusicCatalog.isAuthorized {
            let found = try? await AppleMusicCatalog.shared.songs(ids: [track.id])
            genres = found?[track.id]?.genreNames ?? []
        }
        return SongTempo(bpm: Self.typicalBPM(genres: genres), isExact: false)
    }

    /// ライブラリの同じ曲（曲名とアーティスト名が同じもの）。ライブラリを読めなければ nil
    private static func libraryItem(title: String, artist: String) -> MPMediaItem? {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return nil }
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(value: title, forProperty: MPMediaItemPropertyTitle,
                                                          comparisonType: .equalTo))
        query.addFilterPredicate(MPMediaPropertyPredicate(value: artist, forProperty: MPMediaItemPropertyArtist,
                                                          comparisonType: .equalTo))
        return query.items?.first { $0.beatsPerMinute > 0 } ?? query.items?.first
    }

    /// 速すぎる・遅すぎる BPM は倍・半分にして、光る間隔が見やすい範囲（70〜160）に収める
    private static func normalized(_ bpm: Double) -> Double {
        var value = bpm
        while value > 160 { value /= 2 }
        while value < 70 { value *= 2 }
        return value
    }

    /// ジャンルのおおよそのテンポ（最初に当てはまったもの）
    private static func typicalBPM(genres: [String]) -> Double {
        let table: [(keys: [String], bpm: Double)] = [
            (["drum & bass", "drum and bass", "ドラムンベース"], 172),
            (["punk", "パンク"], 160),
            (["metal", "メタル", "hard rock", "ハードロック"], 140),
            (["anime", "アニメ"], 135),
            (["house", "ハウス", "techno", "テクノ", "dance", "ダンス", "edm", "electronic", "エレクトロ"], 124),
            (["k-pop", "j-pop", "pop", "ポップ"], 118),
            (["rock", "ロック", "alternative", "オルタナティブ"], 122),
            (["country", "カントリー"], 110),
            (["jazz", "ジャズ"], 110),
            (["latin", "ラテン"], 100),
            (["hip-hop", "hip hop", "rap", "ヒップホップ", "ラップ"], 92),
            (["r&b", "soul", "ソウル"], 95),
            (["singer/songwriter", "シンガーソングライター", "folk", "フォーク"], 96),
            (["reggae", "レゲエ"], 80),
            (["soundtrack", "サウンドトラック"], 90),
            (["classical", "クラシック", "ambient", "アンビエント", "new age", "ニューエイジ"], 72),
        ]
        let lowered = genres.map { $0.lowercased() }
        for row in table where lowered.contains(where: { genre in row.keys.contains { genre.contains($0) } }) {
            return row.bpm
        }
        return SongTempo.fallback.bpm
    }
}
