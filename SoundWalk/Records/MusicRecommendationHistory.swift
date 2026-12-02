import Foundation
import SoundWalkCore

/// 新しい再生から順に、端末内の履歴を選曲に必要な値へ集計する。
struct MusicRecommendationHistory {
    struct Summary: Sendable {
        var artists: [String: Double] = [:]
        var names: [String: String] = [:]
        var knownKeys = Set<String>()
        var recentKeys = Set<String>()
        var lastPlayed: [String: Date] = [:]
        var seeds: [String] = []
        var trackIDs: [String] = []
    }

    private enum Period: Int {
        case recent, middle, earlier

        init(ageInDays: Double) {
            if ageInDays < 30 { self = .recent }
            else if ageInDays < 180 { self = .middle }
            else { self = .earlier }
        }

        var weight: Double {
            switch self {
            case .recent: 6
            case .middle: 5
            case .earlier: 4
            }
        }
    }

    private struct ArtistFrequency {
        let name: String
        let normalizedName: String
        let latest: Date
        var count = 0
        var variants: [String: Int] = [:]

        init(name: String, latest: Date) {
            self.name = name
            normalizedName = MusicTextMatching.normalized(name)
            self.latest = latest
        }

        mutating func record(_ name: String) -> String {
            count += 1
            // 辞書で同じキーになる場合も、異なるUnicode表記は個別に正規化する。
            guard !self.name.utf8.elementsEqual(name.utf8) else { return normalizedName }
            let variant = MusicTextMatching.normalized(name)
            if variant != normalizedName { variants[variant, default: 0] += 1 }
            return variant
        }
    }

    private let now: Date
    private var period: Period?
    private var playCount = 0
    private var trackCount = 0
    private var frequencies: [String: ArtistFrequency] = [:]
    private var seenTrackIDs = Set<String>()
    private var summary = Summary()

    init(now: Date) { self.now = now }

    mutating func record(_ play: LocalMusicHistory.RecommendationPlay) {
        let age = now.timeIntervalSince(play.observedAt)
        guard age.isFinite else { return }
        let current = Period(ageInDays: age / 86400)
        if period != current {
            finishPeriod()
            period = current
        }

        // 選ばれなかった曲も、より古い期間で再び候補にならないよう記録する。
        if current != .earlier || trackCount < 25,
           MusicLinks.isCatalogID(play.trackID), seenTrackIDs.insert(play.trackID).inserted, trackCount < 25 {
            summary.trackIDs.append(play.trackID)
            trackCount += 1
        }
        // 端末時刻より後の記録は候補曲には含め、好みの集計からは除く。
        guard age >= 0 else { return }
        playCount += 1
        let artistKey = frequencies[play.artist, default: ArtistFrequency(name: play.artist, latest: play.observedAt)]
            .record(play.artist)
        if !artistKey.isEmpty { summary.names[artistKey] = play.artist }
        let key = Self.trackKey(play.title, normalizedArtist: artistKey)
        // 降順で読むので、最初に現れた記録がその曲の最新の再生になる。
        if summary.knownKeys.insert(key).inserted {
            summary.lastPlayed[key] = max(.distantPast, play.observedAt)
            if age < 14 * 86400 { summary.recentKeys.insert(key) }
        }
    }

    mutating func finish() -> Summary {
        finishPeriod()
        return summary
    }

    static func trackKey(_ title: String, normalizedArtist: String) -> String {
        MusicTextMatching.normalized(title) + "|" + normalizedArtist
    }

    static func trackKey(_ title: String, artist: String) -> String {
        trackKey(title, normalizedArtist: MusicTextMatching.normalized(artist))
    }

    private mutating func finishPeriod() {
        guard let period else { return }
        if let favorite = frequencies.max(by: { lhs, rhs in
            if lhs.value.count != rhs.value.count { return lhs.value.count < rhs.value.count }
            if lhs.value.latest != rhs.value.latest { return lhs.value.latest < rhs.value.latest }
            return lhs.key > rhs.key
        })?.key {
            summary.seeds.append(favorite)
        }
        let weight = period.weight / sqrt(Double(max(playCount, 1)))
        for frequency in frequencies.values {
            var primaryCount = frequency.count
            for (key, count) in frequency.variants {
                addWeight(weight, count: count, for: key)
                primaryCount -= count
            }
            addWeight(weight, count: primaryCount, for: frequency.normalizedName)
        }
        frequencies.removeAll(keepingCapacity: true)
        playCount = 0
        trackCount = 0
        self.period = nil
    }

    private mutating func addWeight(_ weight: Double, count: Int, for artist: String) {
        guard !artist.isEmpty else { return }
        var score = summary.artists[artist, default: 0]
        // 既存の曲ごとの加算を保ち、丸めで順位が変わらないようにする。
        for _ in 0..<count { score += weight }
        summary.artists[artist] = score
    }
}
