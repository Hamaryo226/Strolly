#if DEBUG
import Foundation
import SoundWalkCore

/// 取得元が混ざった候補を実際の選曲規則へ渡す。実アカウントの推薦精度を表す見本ではない。
enum MusicRecommendationsDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("--music-recommendations-demo") }
    static var delaysStart: Bool { ProcessInfo.processInfo.arguments.contains("--demo-recommendation-start-delay") }
    static var delaysRefill: Bool { ProcessInfo.processInfo.arguments.contains("--demo-recommendation-refill-delay") }

    @MainActor static func waitForDelayedSelection(id: String) async {
        guard id == "recommendation-5",
              ProcessInfo.processInfo.arguments.contains("--demo-late-playback-selection") else { return }
        // 取り消し後に応答するサービスを再現する。
        await Task.detached { try? await Task.sleep(for: .seconds(10)) }.value
    }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static let candidates: [MusicRecommendationRanker.Candidate] = (0..<48).map { index in
        let name = index < 16 ? "新しい音" : (index < 32 ? "いつもの余白" : "遠回りのメロディ")
        let genre = index % 3 == 0 ? "Jazz" : "Pop"
        let days = index < 16 ? -index : -180 - index
        let date = now.addingTimeInterval(Double(days) * 86400)
        return MusicRecommendationRanker.Candidate(id: "recommendation-\(index)", title: "\(name) \(index + 1)",
              artist: "表示確認アーティスト \(index % 12 + 1)", genres: [genre], releaseDate: date,
              affinity: Double(8 + index % 6), known: (16..<32).contains(index),
              recentlyPlayed: index == 18, disliked: index == 1)
    }
    static func tracks(artworkURL: URL?) -> [TrackInfo] {
        candidates.map { TrackInfo(id: $0.id, title: $0.title, artist: $0.artist, durationMs: 180_000, artworkURL: artworkURL) }
    }
    static func sections(artworkURL: URL?) -> [MusicHomeSection] {
        let pool = MusicRecommendationRanker.CandidatePool(candidates, now: now, seed: 7)
        var used = Set<String>()
        func shelf(_ category: MusicHomeSection.Personal, _ mode: MusicRecommendationRanker.Mode) -> MusicHomeSection {
            let selected = pool.select(mode: mode, excluding: used)
            used.formUnion(selected.map(\.identity))
            return category.section(items: selected.map {
                MusicShelfItem(id: $0.id, kind: .song, title: $0.title, subtitle: $0.artist, artwork: nil, wideArtworkURL: artworkURL).withSimilarContinuation()
            }, style: .songs)
        }
        let fresh = shelf(.newReleases, .newReleases)
        let discovery = shelf(.discovery, .discovery)
        let mix = MusicHomeSection.Personal.albums.section(items: (0..<6).map {
            MusicShelfItem(id: String(9_000_000_000 + $0), kind: .album, title: "おすすめアルバム \($0 + 1)",
                           subtitle: "表示確認アーティスト \($0 + 1)", artwork: nil, wideArtworkURL: artworkURL)
        })
        return [mix, fresh, discovery]
    }
    static func following(seedID: String, excluding: Set<String>) -> [String] {
        guard let seed = candidates.first(where: { $0.id == seedID }) else { return [] }
        let related = candidates.filter { !excluding.contains($0.id) && !Set(seed.genres).isDisjoint(with: $0.genres) }
        return MusicRecommendationRanker.select(related, mode: .mix, now: now, seed: 17, limit: 10).map(\.id)
    }
    static func album(id: String) -> MusicAlbum? {
        guard isEnabled, let number = Int(id), (9_000_000_000..<9_000_000_006).contains(number) else { return nil }
        let tracks = MusicWorkspaceDemo.tracks.prefix(6).enumerated().map { index, track in
            MusicAlbum.Track(id: track.id, title: track.title, artist: track.artist, durationMs: track.durationMs, number: index + 1, disc: 1)
        }
        return MusicAlbum(id: id, name: "おすすめアルバム \(number - 9_000_000_000 + 1)", artist: "表示確認アーティスト",
                          kind: .album, releaseDate: "2026-10-01", artworkURL: MusicWorkspaceDemo.tracks.first?.artworkURL, tracks: tracks)
    }
}
#endif
